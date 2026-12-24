import Foundation

/// Builds one CSV document (RFC 4180) row by row.
struct CSVWriter {
    private let options: CSVExporter.Options
    private let timestampFormatter: ISO8601DateFormatter
    private let dateFormatter: ISO8601DateFormatter
    private(set) var text: String

    init(options: CSVExporter.Options) {
        self.options = options
        timestampFormatter = ISO8601DateFormatter()
        timestampFormatter.timeZone = options.timeZone
        timestampFormatter.formatOptions = [.withInternetDateTime]
        dateFormatter = ISO8601DateFormatter()
        dateFormatter.timeZone = options.timeZone
        dateFormatter.formatOptions = [.withFullDate]
        text = options.includeBOM ? "\u{FEFF}" : ""
    }

    /// Appends a row of already formatted cells.
    mutating func row(_ cells: [String]) {
        text += cells.joined(separator: String(options.delimiter))
        text += options.lineEnding
    }

    /// Header row; every header is escaped like text.
    mutating func header(_ titles: [String]) {
        row(titles.map { CSVExporter.escape($0, delimiter: options.delimiter) })
    }

    // MARK: - Cell formatting

    /// Free text: neutralized against spreadsheet formulas (if enabled) and quoted when necessary.
    func text(_ value: String?) -> String {
        guard var value, !value.isEmpty else { return "" }
        if options.neutralizeFormulas, let first = value.first, "=+-@\t\r".contains(first) {
            value = "'" + value
        }
        return CSVExporter.escape(value, delimiter: options.delimiter)
    }

    /// ISO 8601 timestamp in the export time zone, e.g. `2026-10-19T04:52:00+02:00`.
    func timestamp(_ date: Date?) -> String {
        date.map { timestampFormatter.string(from: $0) } ?? ""
    }

    /// Calendar date in the export time zone, e.g. `2026-10-19`.
    func date(_ date: Date?) -> String {
        date.map { dateFormatter.string(from: $0) } ?? ""
    }

    /// Whole seconds.
    func seconds(_ interval: TimeInterval) -> String {
        String(format: "%.0f", max(0, interval))
    }

    /// Minutes with two decimals and "." as decimal separator.
    func minutes(_ interval: TimeInterval) -> String {
        String(format: "%.2f", max(0, interval) / 60)
    }

    /// Seconds and minutes as two cells.
    func duration(_ interval: TimeInterval) -> [String] {
        [seconds(interval), minutes(interval)]
    }

    func decimal(_ value: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f", value)
    }

    func integer(_ value: Int) -> String { String(value) }

    func bool(_ value: Bool) -> String { value ? "yes" : "no" }
}
