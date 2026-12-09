import Foundation

public struct FormattedJSONLine: Sendable, Equatable {
    public let lineNumber: Int
    public let text: String
    public let isValidJSON: Bool
    public let truncatedByLineLimit: Bool
    public let truncatedBySizeLimit: Bool
}

public struct JSONLPreviewData: Sendable {
    public let fileName: String
    public let sourceDescription: String?
    public let records: [FormattedJSONLine]
    public let bytesRead: Int
    public let totalFileSize: UInt64
    public let totalSizeLabel: String
    public let stoppedByLineLimit: Bool
    public let stoppedBySizeLimit: Bool
    public let hasMoreData: Bool
    public let invalidCount: Int
    public let truncatedLineCount: Int
}

public enum JSONLFormatter {
    public static func loadAndFormat(
        url: URL,
        config: EffectivePreviewConfig
    ) throws -> JSONLPreviewData {
        let head = try StreamReader.readHeadLines(
            url: url,
            maxLines: config.maxLines,
            maxTotalBytes: config.maxSizeBytes,
            maxLineBytes: config.maxLineBytes
        )
        return format(head: head, fileName: url.lastPathComponent, config: config)
    }

    public static func format(
        head: HeadLinesResult,
        fileName: String,
        config: EffectivePreviewConfig,
        sourceDescription: String? = nil,
        displayTotalSize: UInt64? = nil,
        totalSizeLabel: String = "total"
    ) -> JSONLPreviewData {
        var records: [FormattedJSONLine] = []
        records.reserveCapacity(head.lines.count)
        var invalidCount = 0
        var truncatedLineCount = 0

        for line in head.lines {
            if line.truncatedByLineLimit || line.truncatedBySizeLimit {
                truncatedLineCount += 1
            }

            if let formatted = formatSingleJSON(data: line.data, indent: config.indent) {
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: formatted,
                        isValidJSON: true,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit
                    )
                )
            } else {
                if !line.truncatedByLineLimit && !line.truncatedBySizeLimit {
                    invalidCount += 1
                }
                let raw = String(decoding: line.data, as: UTF8.self)
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: raw,
                        isValidJSON: false,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit
                    )
                )
            }
        }

        return JSONLPreviewData(
            fileName: fileName,
            sourceDescription: sourceDescription,
            records: records,
            bytesRead: head.bytesRead,
            totalFileSize: displayTotalSize ?? head.totalFileSize,
            totalSizeLabel: totalSizeLabel,
            stoppedByLineLimit: head.stoppedByLineLimit,
            stoppedBySizeLimit: head.stoppedBySizeLimit,
            hasMoreData: head.hasMoreData,
            invalidCount: invalidCount,
            truncatedLineCount: truncatedLineCount
        )
    }

    /// Parses a single JSON value from UTF-8 bytes and emits cleanly pretty-printed text.
    /// Preserves exact key ordering, exact numeric lexemes, leaves `/` unescaped,
    /// and decodes printable Unicode escapes (e.g. Chinese / emoji).
    /// Returns `nil` if input is not valid JSON.
    public static func formatSingleJSON(data: Data, indent: Int = 4) -> String? {
        let bytes = [UInt8](data)
        var parser = SinglePassJSONFormatter(bytes: bytes, indentWidth: max(0, indent))
        return parser.run()
    }
}

private struct SinglePassJSONFormatter {
    private let bytes: [UInt8]
    private var idx: Int = 0
    private let indentWidth: Int
    private let maxDepth: Int = 64
    private var output: String = ""

    init(bytes: [UInt8], indentWidth: Int) {
        self.bytes = bytes
        self.indentWidth = indentWidth
        self.output.reserveCapacity(bytes.count + bytes.count / 2)
    }

    mutating func run() -> String? {
        skipWhitespace()
        guard idx < bytes.count else { return nil }
        guard parseValue(depth: 0) else { return nil }
        skipWhitespace()
        guard idx == bytes.count else { return nil }
        return output
    }

    private mutating func skipWhitespace() {
        while idx < bytes.count {
            switch bytes[idx] {
            case 0x20, 0x09, 0x0A, 0x0D:
                idx += 1
            default:
                return
            }
        }
    }

    private mutating func appendIndent(_ depth: Int) {
        guard indentWidth > 0 && depth > 0 else { return }
        output.append(String(repeating: " ", count: depth * indentWidth))
    }

    private mutating func parseValue(depth: Int) -> Bool {
        guard depth <= maxDepth else { return false }
        skipWhitespace()
        guard idx < bytes.count else { return false }

        switch bytes[idx] {
        case 0x7B: // '{'
            return parseObject(depth: depth)
        case 0x5B: // '['
            return parseArray(depth: depth)
        case 0x22: // '"'
            return parseString()
        case 0x74: // 't'
            return parseLiteral("true")
        case 0x66: // 'f'
            return parseLiteral("false")
        case 0x6E: // 'n'
            return parseLiteral("null")
        case 0x2D, 0x30...0x39:
            return parseNumber()
        default:
            return false
        }
    }

    private mutating func parseObject(depth: Int) -> Bool {
        idx += 1 // consume '{'
        skipWhitespace()
        guard idx < bytes.count else { return false }

        if bytes[idx] == 0x7D { // '}'
            idx += 1
            output.append("{}")
            return true
        }

        output.append("{\n")
        var first = true

        while true {
            skipWhitespace()
            guard idx < bytes.count else { return false }
            if !first {
                output.append(",\n")
            }
            first = false

            appendIndent(depth + 1)
            guard bytes[idx] == 0x22 else { return false }
            guard parseString() else { return false }

            skipWhitespace()
            guard idx < bytes.count && bytes[idx] == 0x3A else { return false } // ':'
            idx += 1
            output.append(": ")

            guard parseValue(depth: depth + 1) else { return false }

            skipWhitespace()
            guard idx < bytes.count else { return false }
            if bytes[idx] == 0x2C { // ','
                idx += 1
                continue
            } else if bytes[idx] == 0x7D { // '}'
                idx += 1
                output.append("\n")
                appendIndent(depth)
                output.append("}")
                return true
            } else {
                return false
            }
        }
    }

    private mutating func parseArray(depth: Int) -> Bool {
        idx += 1 // consume '['
        skipWhitespace()
        guard idx < bytes.count else { return false }

        if bytes[idx] == 0x5D { // ']'
            idx += 1
            output.append("[]")
            return true
        }

        output.append("[\n")
        var first = true

        while true {
            skipWhitespace()
            guard idx < bytes.count else { return false }
            if !first {
                output.append(",\n")
            }
            first = false

            appendIndent(depth + 1)
            guard parseValue(depth: depth + 1) else { return false }

            skipWhitespace()
            guard idx < bytes.count else { return false }
            if bytes[idx] == 0x2C { // ','
                idx += 1
                continue
            } else if bytes[idx] == 0x5D { // ']'
                idx += 1
                output.append("\n")
                appendIndent(depth)
                output.append("]")
                return true
            } else {
                return false
            }
        }
    }

    private mutating func parseString() -> Bool {
        guard idx < bytes.count && bytes[idx] == 0x22 else { return false }
        idx += 1 // consume opening '"'
        output.append("\"")

        while idx < bytes.count {
            let b = bytes[idx]
            if b == 0x22 { // closing '"'
                idx += 1
                output.append("\"")
                return true
            } else if b == 0x5C { // '\'
                idx += 1
                guard idx < bytes.count else { return false }
                let esc = bytes[idx]
                idx += 1
                switch esc {
                case 0x22: output.append("\\\"")
                case 0x5C: output.append("\\\\")
                case 0x2F: output.append("/") // unescape \/ -> /
                case 0x62: output.append("\\b")
                case 0x66: output.append("\\f")
                case 0x6E: output.append("\\n")
                case 0x72: output.append("\\r")
                case 0x74: output.append("\\t")
                case 0x75: // \uXXXX
                    guard let codeUnit = parseHex4() else { return false }
                    if (0xD800...0xDBFF).contains(codeUnit) {
                        if idx + 1 < bytes.count && bytes[idx] == 0x5C && bytes[idx + 1] == 0x75 {
                            idx += 2
                            guard let lowUnit = parseHex4(), (0xDC00...0xDFFF).contains(lowUnit) else {
                                return false
                            }
                            let combined = 0x10000 + ((UInt32(codeUnit) - 0xD800) << 10) + (UInt32(lowUnit) - 0xDC00)
                            if let scalar = UnicodeScalar(combined) {
                                output.unicodeScalars.append(scalar)
                            } else {
                                return false
                            }
                        } else {
                            output.append(String(format: "\\u%04x", codeUnit))
                        }
                    } else if (0xDC00...0xDFFF).contains(codeUnit) {
                        output.append(String(format: "\\u%04x", codeUnit))
                    } else {
                        appendDecodedScalar(codeUnit)
                    }
                default:
                    return false
                }
            } else if b < 0x20 {
                return false
            } else if b < 0x80 {
                output.unicodeScalars.append(UnicodeScalar(b))
                idx += 1
            } else {
                let seqStart = idx
                let expectedLen: Int
                if (b & 0xE0) == 0xC0 {
                    expectedLen = 2
                } else if (b & 0xF0) == 0xE0 {
                    expectedLen = 3
                } else if (b & 0xF8) == 0xF0 {
                    expectedLen = 4
                } else {
                    return false
                }
                guard idx + expectedLen <= bytes.count else { return false }
                let slice = bytes[seqStart..<(seqStart + expectedLen)]
                guard let str = String(bytes: slice, encoding: .utf8) else { return false }
                output.append(str)
                idx += expectedLen
            }
        }
        return false
    }

    private mutating func parseHex4() -> UInt16? {
        guard idx + 4 <= bytes.count else { return nil }
        var value: UInt16 = 0
        for _ in 0..<4 {
            let b = bytes[idx]
            idx += 1
            let digit: UInt16
            switch b {
            case 0x30...0x39: digit = UInt16(b - 0x30)
            case 0x41...0x46: digit = UInt16(b - 0x41 + 10)
            case 0x61...0x66: digit = UInt16(b - 0x61 + 10)
            default: return nil
            }
            value = (value << 4) | digit
        }
        return value
    }

    private mutating func appendDecodedScalar(_ codeUnit: UInt16) {
        switch codeUnit {
        case 0x22: output.append("\\\"")
        case 0x5C: output.append("\\\\")
        case 0x08: output.append("\\b")
        case 0x0C: output.append("\\f")
        case 0x0A: output.append("\\n")
        case 0x0D: output.append("\\r")
        case 0x09: output.append("\\t")
        case 0x00..<0x20, 0x7F:
            output.append(String(format: "\\u%04x", codeUnit))
        default:
            if let scalar = UnicodeScalar(codeUnit) {
                output.unicodeScalars.append(scalar)
            } else {
                output.append(String(format: "\\u%04x", codeUnit))
            }
        }
    }

    private mutating func parseLiteral(_ literal: String) -> Bool {
        let litBytes = Array(literal.utf8)
        guard idx + litBytes.count <= bytes.count else { return false }
        for i in 0..<litBytes.count {
            if bytes[idx + i] != litBytes[i] {
                return false
            }
        }
        idx += litBytes.count
        output.append(literal)
        return true
    }

    private mutating func parseNumber() -> Bool {
        let start = idx
        if bytes[idx] == 0x2D { // '-'
            idx += 1
            guard idx < bytes.count else { return false }
        }
        if bytes[idx] == 0x30 { // '0'
            idx += 1
        } else if (0x31...0x39).contains(bytes[idx]) {
            idx += 1
            while idx < bytes.count && (0x30...0x39).contains(bytes[idx]) {
                idx += 1
            }
        } else {
            return false
        }

        if idx < bytes.count && bytes[idx] == 0x2E { // '.'
            idx += 1
            guard idx < bytes.count && (0x30...0x39).contains(bytes[idx]) else { return false }
            while idx < bytes.count && (0x30...0x39).contains(bytes[idx]) {
                idx += 1
            }
        }

        if idx < bytes.count && (bytes[idx] == 0x65 || bytes[idx] == 0x45) { // 'e' / 'E'
            idx += 1
            if idx < bytes.count && (bytes[idx] == 0x2B || bytes[idx] == 0x2D) {
                idx += 1
            }
            guard idx < bytes.count && (0x30...0x39).contains(bytes[idx]) else { return false }
            while idx < bytes.count && (0x30...0x39).contains(bytes[idx]) {
                idx += 1
            }
        }

        if let lexeme = String(bytes: bytes[start..<idx], encoding: .utf8) {
            output.append(lexeme)
            return true
        }
        return false
    }
}
