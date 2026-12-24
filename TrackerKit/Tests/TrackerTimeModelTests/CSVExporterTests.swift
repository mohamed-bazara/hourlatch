import Foundation
import Testing
import TrackerCore
@testable import TrackerTimeModel

@Suite("CSVExporter")
struct CSVExporterTests {
    typealias F = Fixture
    let options = CSVExporter.Options(timeZone: Fixture.timeZone)

    /// Minimal RFC 4180 parser for round-trip checks.
    func parse(_ csv: String, delimiter: Character = ";") -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = Array(csv.hasPrefix("\u{FEFF}") ? String(csv.dropFirst()) : csv)[...]
        while let character = iterator.popFirst() {
            if quoted {
                if character == "\"" {
                    if iterator.first == "\"" {
                        field.append("\"")
                        iterator.removeFirst()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"" {
                quoted = true
            } else if character == delimiter {
                row.append(field)
                field = ""
            } else if character == "\r\n" || character == "\n" {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
        }
        return rows
    }

    var detailedSegment: ActivitySegment {
        var classification = F.work(project: "Client; \"Spezial\"", activity: .research)
        classification.topic = "Compare solar storage offers"
        classification.areaID = 2
        classification.needsReview = true
        return ActivitySegment(
            id: 9,
            start: F.t("09:00"),
            end: F.t("09:12:30"),
            bundleID: "com.apple.Safari",
            appName: "Safari",
            domain: "example.com",
            classification: classification,
            detail: SegmentDetail(
                windowTitle: "Geheimer Fenstertitel",
                url: "https://example.com/private/path?q=suchbegriff",
                documentPath: "/Users/alex/Documents/Vertrag.docx",
                topic: "Geheimes Detailthema",
                createdAt: F.t("09:00")
            )
        )
    }

    @Test("RFC 4180 quoting")
    func escaping() {
        #expect(CSVExporter.escape("plain") == "plain")
        #expect(CSVExporter.escape("a;b") == "\"a;b\"")
        #expect(CSVExporter.escape("a,b") == "a,b")
        #expect(CSVExporter.escape("a,b", delimiter: ",") == "\"a,b\"")
        #expect(CSVExporter.escape("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSVExporter.escape("two\nlines") == "\"two\nlines\"")
        #expect(CSVExporter.escape("crlf\r\nline") == "\"crlf\r\nline\"")
    }

    @Test("Segment CSV: headers, BOM, CRLF, ISO timestamps, seconds and minutes")
    func segmentFormat() throws {
        let naming = CSVExporter.Naming(areas: AreaRollupTests.areas)
        let csv = CSVExporter.segmentsCSV([detailedSegment], naming: naming, options: options)
        #expect(csv.hasPrefix("\u{FEFF}Start;End;Duration (s);Duration (min);Area;Project;Activity;Topic;App;Bundle ID;"))
        #expect(Array(Data(csv.utf8).prefix(3)) == [0xEF, 0xBB, 0xBF])
        #expect(csv.hasSuffix("\r\n"))

        let rows = parse(csv)
        #expect(rows.count == 2)
        let header = rows[0]
        let row = Dictionary(uniqueKeysWithValues: zip(header, rows[1]))
        #expect(row["Start"] == "2026-10-19T09:00:00+02:00")
        #expect(row["End"] == "2026-10-19T09:12:30+02:00")
        #expect(row["Duration (s)"] == "750")
        #expect(row["Duration (min)"] == "12.50")
        #expect(row["Project"] == "Client; \"Spezial\"")
        #expect(row["Category"] == "Coding")
        #expect(row["Area"] == "Products")
        #expect(row["Type"] == "Work")
        #expect(row["Activity"] == "Research")
        #expect(row["Topic"] == "Compare solar storage offers")
        #expect(row["Needs review"] == "yes")
        #expect(row["Confidence"] == "0.90")
    }

    @Test("Segment CSV never contains details: titles, URLs, paths, the 24 h topic")
    func segmentPrivacy() {
        let csv = CSVExporter.segmentsCSV([detailedSegment], options: options)
        for secret in ["Geheimer Fenstertitel", "private/path", "suchbegriff", "https://", "Vertrag.docx", "/Users/", "Detailthema"] {
            #expect(!csv.contains(secret), "CSV leaks \(secret)")
        }
        #expect(csv.contains("example.com"))
    }

    @Test("Segment CSV: topic only sanitized and never for privacy zones; unknown area is \"Unassigned\"")
    func segmentTopicAndArea() {
        var segment = detailedSegment
        segment.classification.areaID = nil
        segment.classification.topic = "Mail to max@example.com about invoice 4711000099 and appointment"
        let rows = parse(CSVExporter.segmentsCSV([segment], options: options))
        let row = Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1]))
        #expect(row["Area"] == "Unassigned")
        let topic = row["Topic"] ?? ""
        #expect(!topic.contains("@"))
        #expect(!topic.contains("4711000099"))
        #expect(topic.split(separator: " ").count <= 5)

        segment.classification.isPrivacyZone = true
        segment.classification.topic = "solar storage offer"
        let zone = parse(CSVExporter.segmentsCSV([segment], options: options))
        #expect(Dictionary(uniqueKeysWithValues: zip(zone[0], zone[1]))["Topic"] == "")
    }

    @Test("Segment CSV: a project's area is used when the segment has none")
    func segmentProjectArea() {
        var segment = detailedSegment
        segment.classification.areaID = nil
        segment.classification.projectName = "Website"
        let project = Project(name: "Website", areaID: 1, createdAt: Fixture.t("08:00"))
        let naming = CSVExporter.Naming(areas: AreaRollupTests.areas, projects: [project])
        let rows = parse(CSVExporter.segmentsCSV([segment], naming: naming, options: options))
        #expect(Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1]))["Area"] == "Agency")
    }

    @Test("Options: delimiter, no BOM, formula neutralization")
    func optionVariants() {
        var segment = detailedSegment
        segment.classification.projectName = "=HYPERLINK(\"x\")"
        let csv = CSVExporter.segmentsCSV(
            [segment], options: CSVExporter.Options(delimiter: ",", includeBOM: false, timeZone: F.timeZone)
        )
        #expect(csv.hasPrefix("Start,End,"))
        let rows = parse(csv, delimiter: ",")
        let row = Dictionary(uniqueKeysWithValues: zip(rows[0], rows[1]))
        #expect(row["Project"] == "'=HYPERLINK(\"x\")")
        #expect(row["Duration (min)"] == "12.50")
    }

    @Test("Timeline, day summary and project CSVs")
    func timelineExports() throws {
        let timeline = F.build(ExampleDayTests.segments, ExampleDayTests.presence)

        let blocks = parse(CSVExporter.timelineCSV([timeline], options: options))
        #expect(blocks.first == [
            "Day", "Start", "End", "Duration (s)", "Duration (min)", "State", "Area", "Project", "Activity",
            "App", "Bundle ID", "Domain", "Category", "Organization",
        ])
        #expect(blocks.count == timeline.blocks.count + 1)
        #expect(blocks[1][0] == "2026-10-19")
        #expect(blocks[1][5] == "Offline")
        let evening = try #require(blocks.first { $0[1] == "2026-10-19T19:00:00+02:00" })
        #expect(evening[5] == "Leisure")
        #expect(evening[11] == "youtube.com")
        #expect(evening[3] == "9000")
        #expect(evening[4] == "150.00")
        let distraction = try #require(blocks.first { $0[5] == "Distraction" })
        #expect(distraction[12] == "Entertainment")
        #expect(distraction[6] == "Unassigned")
        #expect(blocks.first { $0[5] == "Meeting" }?[8] == "Meeting")
        #expect(blocks.first { $0[5] == "Offline" }?[6] == "")

        let days = parse(CSVExporter.daySummariesCSV([timeline], options: options))
        let day = Dictionary(uniqueKeysWithValues: zip(days[0], days[1]))
        #expect(day["Day"] == "2026-10-19")
        #expect(day["Mac active from"] == "2026-10-19T04:00:00+02:00")
        #expect(day["Work start"] == "2026-10-19T04:52:00+02:00")
        #expect(day["Work end"] == "2026-10-19T19:00:00+02:00")
        #expect(day["Work time (min)"] == "766.00")
        #expect(day["Leisure (min)"] == "202.00")
        #expect(day["Distractions (count)"] == "1")
        #expect(day["Breaks (count)"] == "2")
        #expect(day["Context switches"] == "6")

    }

    @Test("Project summary: one row per area and project with activities and permanent topics")
    func projectSummary() throws {
        let timeline = AreaRollupTests.timeline([
            Fixture.segment("09:00", "10:00", Fixture.vsCode, AreaRollupTests.c(Fixture.work(), area: 1, project: "Website", topic: "Rebuild home page")),
            Fixture.segment("10:00", "10:30", Fixture.vsCode, AreaRollupTests.c(Fixture.work(activity: .research), area: 1, project: "Website", topic: "rebuild home page")),
            Fixture.segment("10:30", "11:00", Fixture.notion, AreaRollupTests.c(Fixture.work(), area: 1)),
            Fixture.segment("19:00", "20:00", Fixture.youTube, AreaRollupTests.c(Fixture.entertainment, area: 4, topic: "Music theory basics")),
        ])
        let website = Project(name: "Website", areaID: 1, createdAt: Fixture.t("08:00"))
        let overview = AreaOverview(timelines: [timeline], projects: [website], areas: AreaRollupTests.areas)
        let rows = parse(CSVExporter.projectSummaryCSV(overview, areas: AreaRollupTests.areas, options: options))
        let header = rows[0]
        #expect(header.prefix(7) == ["Area", "Type", "Counts as", "Project", "Total (s)", "Total (min)", "Share of area (%)"])
        #expect(header.last == "Topics")
        #expect(rows.count == 4)
        let row = Dictionary(uniqueKeysWithValues: zip(header, try #require(rows.first { $0[3] == "Website" })))
        #expect(row["Area"] == "Agency")
        #expect(row["Type"] == "Work")
        #expect(row["Total (min)"] == "90.00")
        #expect(row["Share of area (%)"] == "75.0")
        #expect(row["Research (min)"] == "30.00")
        #expect(row["Topics"] == "Rebuild home page")
        let noProject = Dictionary(uniqueKeysWithValues: zip(header, try #require(rows.first { $0[0] == "Agency" && $0[3] == "(no project)" })))
        #expect(noProject["Total (min)"] == "30.00")
        let consumption = Dictionary(uniqueKeysWithValues: zip(header, try #require(rows.first { $0[0] == "Personal Media" })))
        #expect(consumption["Type"] == "Personal")
        #expect(consumption["Counts as"] == "distracting")
        #expect(consumption["Topics"] == "Music theory basics")
    }
}
