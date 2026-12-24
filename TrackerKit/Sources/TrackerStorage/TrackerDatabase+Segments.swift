import Foundation
import TrackerCore

// MARK: - Segments and their 24 h details

extension TrackerDatabase {
    /// Inserts a new segment and returns its id (`segment.id` is ignored).
    ///
    /// - `classification.projectName` is resolved to a project (case-insensitive); a missing project is created
    ///   with `classification.organization`.
    /// - The area is `classification.areaID`, else the project's area, else the area named like the organization.
    /// - With an area but no project, the segment belongs to the area's catch-all project ("Other").
    /// - `classification.topic` is stored permanently (``TopicSanitizer/persistent(_:)``), except for privacy zones.
    /// - `segment.detail` is stored as 24 h detail. A `classification.topic` without detail is stored as a
    ///   topic-only detail (created at `segment.start`). Privacy-zone segments never get details.
    @discardableResult
    public func insertSegment(_ segment: ActivitySegment) throws -> Int64 {
        try sync { connection in
            try connection.transaction {
                let classification = segment.classification
                let (projectID, areaID) = try resolveAssignment(connection, classification)
                let topic = classification.isPrivacyZone ? nil : TopicSanitizer.persistent(classification.topic)
                try connection.run(SegmentSQL.insert, [
                    segment.start, segment.end, segment.bundleID, segment.appName, segment.domain,
                    classification.categoryID, classification.scope.rawValue, projectID, classification.organization,
                    classification.activityType.rawValue, classification.confidence, classification.source.rawValue,
                    classification.needsReview, classification.isPrivacyZone, classification.stateOverride?.rawValue,
                    segment.reviewed, areaID, topic,
                ])
                let id = connection.lastInsertRowID
                noteSpan(.segments, start: segment.start, end: segment.end)
                if !classification.isPrivacyZone,
                   let detail = Self.detailToStore(segment.detail, topic: classification.topic, createdAt: segment.start) {
                    try writeDetail(connection, segmentID: id, detail)
                }
                return id
            }
        }
    }

    /// Moves the end of a running segment (called on every sample while the context is unchanged).
    public func updateSegmentEnd(id: Int64, end: Date) throws {
        try sync { connection in
            guard let start = try connection.queryFirst(SegmentSQL.updateEnd, [end, id], { $0.date(0) }) else {
                throw TrackerDatabaseError.notFound("segment")
            }
            noteSpan(.segments, start: start, end: end)
        }
    }

    /// Replaces the classification of a segment (re-resolving its project and area). `reviewed` is left unchanged.
    /// A non-nil `topic` is stored permanently and as detail; a nil topic keeps the stored one.
    /// `isPrivacyZone == true` deletes any stored detail and topic.
    public func updateClassification(segmentID: Int64, _ classification: Classification) throws {
        try sync { connection in
            try connection.transaction {
                let found = try applyClassification(connection, segmentIDs: [segmentID], classification,
                                                    needsReview: classification.needsReview, reviewed: nil)
                guard found == 1 else { throw TrackerDatabaseError.notFound("segment") }
            }
        }
    }

    /// Applies the result of the evening review to all given segments: sets `classification`,
    /// `reviewed = true` and `needsReview = false`. Unknown ids are skipped. Returns the number of updated segments.
    @discardableResult
    public func applyReview(segmentIDs: [Int64], classification: Classification) throws -> Int {
        guard !segmentIDs.isEmpty else { return 0 }
        return try sync { connection in
            try connection.transaction {
                try applyClassification(connection, segmentIDs: segmentIDs, classification, needsReview: false, reviewed: true)
            }
        }
    }

    /// Sets the permanent topic of a segment (sanitized, at most 5 words; `nil` or nothing left clears it).
    /// Ignored for privacy-zone segments. Window titles must never be passed here – only AI topics.
    public func setTopic(segmentID: Int64, _ topic: String?) throws {
        let clean = TopicSanitizer.persistent(topic)
        try sync { connection in
            guard let isPrivacyZone = try connection.queryFirst(SegmentSQL.isPrivacyZone, [segmentID], { $0.bool(0) }) else {
                throw TrackerDatabaseError.notFound("segment")
            }
            guard !isPrivacyZone else { return }
            try connection.run(SegmentSQL.setTopic, [clean, segmentID])
        }
    }

    /// Removes the permanent topic of every segment whose app or domain lies in `zones` (a privacy zone was added
    /// after the fact), then truncates the WAL so the old text does not linger. Returns the number of cleared topics.
    @discardableResult
    public func clearTopics(in zones: PrivacyZones) throws -> Int {
        try sync { connection in
            let ids = try connection.query(SegmentSQL.withTopic) { row -> Int64? in
                let inZone = zones.containsApp(bundleID: row.string(1) ?? "", appName: row.string(2) ?? "")
                    || zones.containsHost(row.string(3))
                return inZone ? row.int64(0) : nil
            }
            guard !ids.isEmpty else { return 0 }
            try connection.transaction {
                for id in ids {
                    try connection.run(SegmentSQL.setTopic, [String?.none, id])
                }
            }
            try connection.checkpointTruncate()
            return ids.count
        }
    }

    /// Stores (or merges into) the 24 h detail of a segment. Non-nil fields replace stored values, nil fields keep
    /// them; the oldest `createdAt` wins so retention counts from the first capture.
    /// Returns `false` (and stores nothing) for privacy-zone segments or a detail without content.
    @discardableResult
    public func upsertDetail(segmentID: Int64, _ detail: SegmentDetail) throws -> Bool {
        try sync { connection in
            guard let isPrivacyZone = try connection.queryFirst(SegmentSQL.isPrivacyZone, [segmentID], { $0.bool(0) }) else {
                throw TrackerDatabaseError.notFound("segment")
            }
            guard !isPrivacyZone, detail.hasContent else { return false }
            try writeDetail(connection, segmentID: segmentID, detail)
            return true
        }
    }

    /// Segments overlapping `[from, to)`, ordered by start. `classification.projectName` is the stored project name.
    /// `classification.topic` is the permanent topic only (the 24 h topic stays in `detail.topic`, it may be a title).
    /// With `includeDetails`, `detail` is filled while the detail still exists and,
    /// with `detailsNotBefore` (usually `now - detailRetention`), was created at or after that time – so an
    /// expired detail is never returned, even before the next purge deleted it.
    public func segments(from: Date, to: Date, includeDetails: Bool = false, detailsNotBefore: Date? = nil) throws -> [ActivitySegment] {
        try sync { connection in
            let lower = try lowerStartBound(connection, .segments, from: from)
            if includeDetails {
                return try connection.query(SegmentSQL.rangeWithDetails, [Self.detailCutoff(detailsNotBefore), lower, to, from], Self.makeSegment)
            }
            return try connection.query(SegmentSQL.range, [lower, to, from], Self.makeSegment)
        }
    }

    /// One segment by id, or `nil`. Details as in ``segments(from:to:includeDetails:detailsNotBefore:)``.
    public func segment(id: Int64, includeDetails: Bool = false, detailsNotBefore: Date? = nil) throws -> ActivitySegment? {
        try sync { connection in
            if includeDetails {
                return try connection.queryFirst(SegmentSQL.byIDWithDetails, [Self.detailCutoff(detailsNotBefore), id], Self.makeSegment)
            }
            return try connection.queryFirst(SegmentSQL.byID, [id], Self.makeSegment)
        }
    }

    /// The segment with the latest start (e.g. to continue it after a restart), or `nil`.
    /// Details as in ``segments(from:to:includeDetails:detailsNotBefore:)``.
    public func latestSegment(includeDetails: Bool = false, detailsNotBefore: Date? = nil) throws -> ActivitySegment? {
        try sync { connection in
            if includeDetails {
                return try connection.queryFirst(SegmentSQL.latestWithDetails, [Self.detailCutoff(detailsNotBefore)], Self.makeSegment)
            }
            return try connection.queryFirst(SegmentSQL.latest, [], Self.makeSegment)
        }
    }

    /// Start of the earliest recorded segment, or `nil` without segments (e.g. for an "all time" range).
    public func earliestSegmentStart() throws -> Date? {
        try sync { connection in
            try connection.queryFirst(SegmentSQL.earliestStart) { row in row.isNull(0) ? nil : row.date(0) }
        }
    }

    /// Segments overlapping `[from, to)` with `needsReview` set and not yet reviewed, ordered by start,
    /// with their details if still present (and not older than `detailsNotBefore`).
    public func segmentsNeedingReview(from: Date, to: Date, detailsNotBefore: Date? = nil) throws -> [ActivitySegment] {
        try sync { connection in
            let lower = try lowerStartBound(connection, .segments, from: from)
            return try connection.query(SegmentSQL.needingReview, [Self.detailCutoff(detailsNotBefore), lower, to, from], Self.makeSegment)
        }
    }

    /// Deletes every segment overlapping `[from, to)` (same selection as ``segments(from:to:includeDetails:)``)
    /// together with its details. Returns the number of deleted segments.
    @discardableResult
    public func deleteSegments(from: Date, to: Date) throws -> Int {
        try sync { connection in
            let lower = try lowerStartBound(connection, .segments, from: from)
            let deleted = try connection.run(SegmentSQL.deleteRange, [lower, to, from])
            if deleted > 0 {
                try connection.checkpointTruncate()
            }
            return deleted
        }
    }

    // MARK: - Internal

    /// Updates the classification columns of the given segments; returns how many exist.
    /// Must be called inside a transaction with the lock held.
    func applyClassification(
        _ connection: SQLiteConnection,
        segmentIDs: [Int64],
        _ classification: Classification,
        needsReview: Bool,
        reviewed: Bool?
    ) throws -> Int {
        let (projectID, areaID) = try resolveAssignment(connection, classification)
        let topic = classification.isPrivacyZone ? nil : TopicSanitizer.persistent(classification.topic)
        var updated = 0
        for segmentID in segmentIDs {
            let start = try connection.queryFirst(SegmentSQL.updateClassification, [
                classification.categoryID, classification.scope.rawValue, projectID, classification.organization,
                classification.activityType.rawValue, classification.confidence, classification.source.rawValue,
                needsReview, classification.isPrivacyZone, classification.stateOverride?.rawValue, reviewed,
                areaID, topic, segmentID,
            ], { $0.date(0) })
            guard let start else { continue }
            updated += 1
            if classification.isPrivacyZone {
                try connection.run(SegmentSQL.setTopic, [String?.none, segmentID])
                try connection.run(SegmentSQL.deleteDetail, [segmentID])
            } else if let topic = classification.topic {
                let detail = SegmentDetail(windowTitle: nil, url: nil, documentPath: nil, topic: topic, createdAt: start)
                try writeDetail(connection, segmentID: segmentID, detail)
            }
        }
        return updated
    }

    /// Project and area of a classification. Time in an area never stays without a project: it belongs to the area's
    /// catch-all, and a catch-all of another area is replaced by the one of the segment's own area.
    /// Must be called inside a transaction with the lock held.
    func resolveAssignment(_ connection: SQLiteConnection, _ classification: Classification) throws -> (projectID: Int64?, areaID: Int64?) {
        let projectID = try resolveProjectID(connection, name: classification.projectName, organization: classification.organization)
        let catchAllArea = try projectID.flatMap { id in
            try connection.queryFirst(ProjectSQL.catchAllArea, [id]) { $0.isNull(0) ? nil : $0.int64(0) }
        }
        // "Other" exists in every area, so its own area says less than the organization.
        let organizationArea = catchAllArea == nil ? nil : try activeAreaID(connection, forOrganization: classification.organization)
        let areaID = try classification.areaID ?? organizationArea ?? resolveAreaID(connection, classification, projectID: projectID)
        guard let areaID, projectID == nil || (catchAllArea != nil && catchAllArea != areaID) else { return (projectID, areaID) }
        return (try SchemaV3.catchAllID(connection, areaID: areaID, now: Date()), areaID)
    }

    /// Area of a classification: explicit, else the project's, else the area named like the organization.
    /// The two fallbacks skip archived areas: new time of an archived area's projects is "Unassigned".
    func resolveAreaID(_ connection: SQLiteConnection, _ classification: Classification, projectID: Int64?) throws -> Int64? {
        if let areaID = classification.areaID { return areaID }
        if let projectID,
           let areaID = try connection.queryFirst(SegmentSQL.projectArea, [projectID], { $0.isNull(0) ? nil : $0.int64(0) }) {
            return areaID
        }
        return try activeAreaID(connection, forOrganization: classification.organization)
    }

    private func activeAreaID(_ connection: SQLiteConnection, forOrganization organization: String?) throws -> Int64? {
        guard let name = Self.normalizedProjectName(organization),
              let area = try findArea(connection, named: name), !area.isArchived
        else { return nil }
        return area.id
    }

    /// Binding for the detail join: details created before it are treated as gone.
    static func detailCutoff(_ notBefore: Date?) -> Date {
        notBefore ?? .distantPast
    }

    func writeDetail(_ connection: SQLiteConnection, segmentID: Int64, _ detail: SegmentDetail) throws {
        try connection.run(SegmentSQL.upsertDetail, [
            segmentID, detail.windowTitle, detail.url, detail.documentPath, detail.topic, detail.createdAt,
        ])
    }

    /// What `insertSegment` stores as detail: the given detail (topic falling back to the classification's),
    /// or a topic-only detail.
    static func detailToStore(_ detail: SegmentDetail?, topic: String?, createdAt: Date) -> SegmentDetail? {
        if var detail {
            if detail.topic == nil {
                detail.topic = topic
            }
            return detail.hasContent ? detail : nil
        }
        guard let topic else { return nil }
        return SegmentDetail(windowTitle: nil, url: nil, documentPath: nil, topic: topic, createdAt: createdAt)
    }

    static func makeSegment(_ row: SQLiteRow) -> ActivitySegment {
        var classification = Classification(
            categoryID: row.string(6) ?? BuiltInCategory.other.id,
            scope: row.string(7).flatMap(Scope.init(rawValue:)) ?? .unknown,
            projectName: row.string(8),
            organization: row.string(9),
            areaID: row.isNull(23) ? nil : row.int64(23),
            activityType: row.string(10).flatMap(ActivityType.init(rawValue:)) ?? .other,
            confidence: row.double(11),
            source: row.string(12).flatMap(ClassificationSource.init(rawValue:)) ?? .fallback,
            topic: row.string(24),
            needsReview: row.bool(13),
            isPrivacyZone: row.bool(14),
            stateOverride: row.string(15).flatMap(TimeState.init(rawValue:))
        )
        var detail: SegmentDetail?
        if !row.isNull(17) {
            detail = SegmentDetail(
                windowTitle: row.string(18),
                url: row.string(19),
                documentPath: row.string(20),
                topic: row.string(21),
                createdAt: row.date(22)
            )

        }
        return ActivitySegment(
            id: row.int64(0),
            start: row.date(1),
            end: row.date(2),
            bundleID: row.string(3) ?? "",
            appName: row.string(4) ?? "",
            domain: row.string(5),
            classification: classification,
            reviewed: row.bool(16),
            detail: detail
        )
    }
}

extension SegmentDetail {
    /// True if at least one content field is set.
    var hasContent: Bool {
        windowTitle != nil || url != nil || documentPath != nil || topic != nil
    }
}

/// SQL of the segment API. Static strings, so prepared statements are cached per text.
enum SegmentSQL {
    static let insert = """
        INSERT INTO segments (start, "end", bundle_id, app_name, domain, category_id, scope, project_id, organization,
                              activity_type, confidence, source, needs_review, is_privacy_zone, state_override, reviewed,
                              area_id, topic)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    static let updateEnd = """
        UPDATE segments SET "end" = ? WHERE id = ? RETURNING start
        """

    static let updateClassification = """
        UPDATE segments
        SET category_id = ?, scope = ?, project_id = ?, organization = ?, activity_type = ?, confidence = ?,
            source = ?, needs_review = ?, is_privacy_zone = ?, state_override = ?, reviewed = COALESCE(?, reviewed),
            area_id = ?, topic = COALESCE(?, topic)
        WHERE id = ?
        RETURNING start
        """

    static let isPrivacyZone = "SELECT is_privacy_zone FROM segments WHERE id = ?"
    static let setTopic = "UPDATE segments SET topic = ? WHERE id = ?"
    static let withTopic = "SELECT id, bundle_id, app_name, domain FROM segments WHERE topic IS NOT NULL"
    /// The project's area if it is not archived.
    static let projectArea = """
        SELECT p.area_id FROM projects p JOIN areas a ON a.id = p.area_id WHERE p.id = ? AND a.archived = 0
        """

    static let upsertDetail = """
        INSERT INTO segment_details (segment_id, window_title, url, document_path, topic, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (segment_id) DO UPDATE SET
            window_title  = COALESCE(excluded.window_title, window_title),
            url           = COALESCE(excluded.url, url),
            document_path = COALESCE(excluded.document_path, document_path),
            topic         = COALESCE(excluded.topic, topic),
            created_at    = MIN(created_at, excluded.created_at)
        """

    static let deleteDetail = "DELETE FROM segment_details WHERE segment_id = ?"

    /// Column order is relied upon by `TrackerDatabase.makeSegment`.
    /// With details, the first binding is the detail cutoff (details created before it are not joined).
    private static func select(details: Bool) -> String {
        let detailColumns = details
            ? "d.segment_id, d.window_title, d.url, d.document_path, d.topic, d.created_at"
            : "NULL, NULL, NULL, NULL, NULL, NULL"
        let detailJoin = details ? "\nLEFT JOIN segment_details d ON d.segment_id = s.id AND d.created_at >= ?" : ""
        return """
            SELECT s.id, s.start, s."end", s.bundle_id, s.app_name, s.domain, s.category_id, s.scope, p.name,
                   s.organization, s.activity_type, s.confidence, s.source, s.needs_review, s.is_privacy_zone,
                   s.state_override, s.reviewed, \(detailColumns), s.area_id, s.topic
            FROM segments s
            LEFT JOIN projects p ON p.id = s.project_id\(detailJoin)
            """
    }

    /// Bindings: lower start bound, `to`, `from` (after the detail cutoff in the variants with details).
    private static let overlapping = "s.start >= ? AND s.start < ? AND s.\"end\" > ?"

    static let range = select(details: false) + "\nWHERE \(overlapping)\nORDER BY s.start, s.id"
    static let rangeWithDetails = select(details: true) + "\nWHERE \(overlapping)\nORDER BY s.start, s.id"
    static let byID = select(details: false) + "\nWHERE s.id = ?"
    static let byIDWithDetails = select(details: true) + "\nWHERE s.id = ?"
    static let latest = select(details: false) + "\nORDER BY s.start DESC, s.id DESC LIMIT 1"
    static let earliestStart = "SELECT MIN(start) FROM segments"
    static let latestWithDetails = select(details: true) + "\nORDER BY s.start DESC, s.id DESC LIMIT 1"
    static let needingReview = select(details: true)
        + "\nWHERE s.needs_review = 1 AND s.reviewed = 0 AND \(overlapping)\nORDER BY s.start, s.id"

    static let deleteRange = """
        DELETE FROM segments WHERE start >= ? AND start < ? AND "end" > ?
        """
}
