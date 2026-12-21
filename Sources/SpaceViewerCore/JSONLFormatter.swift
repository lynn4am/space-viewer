import Foundation

public struct FormattedJSONLine: Sendable, Equatable {
    public let lineNumber: Int
    public let text: String
    public let isValidJSON: Bool
    public let truncatedByLineLimit: Bool
    public let truncatedBySizeLimit: Bool
    public let fellBackByOutputLimit: Bool

    public init(
        lineNumber: Int,
        text: String,
        isValidJSON: Bool,
        truncatedByLineLimit: Bool,
        truncatedBySizeLimit: Bool,
        fellBackByOutputLimit: Bool = false
    ) {
        self.lineNumber = lineNumber
        self.text = text
        self.isValidJSON = isValidJSON
        self.truncatedByLineLimit = truncatedByLineLimit
        self.truncatedBySizeLimit = truncatedBySizeLimit
        self.fellBackByOutputLimit = fellBackByOutputLimit
    }
}

public enum SingleJSONFormatResult: Sendable, Equatable {
    case formatted(String)
    case outputLimitExceeded
    case invalidJSON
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
    public static let minPerLineOutputBytes = 256 * 1024
    public static let maxPerLineOutputBytes = 1 * 1024 * 1024
    public static let minTotalOutputBytes = 1 * 1024 * 1024
    public static let maxTotalOutputBytes = 4 * 1024 * 1024

    public static func defaultMaxOutputBytes(forLineByteCount byteCount: Int) -> Int {
        let clampedInput = max(0, byteCount)
        let scaled = clampedInput > maxPerLineOutputBytes / 4 ? maxPerLineOutputBytes : clampedInput * 4
        return min(max(scaled, minPerLineOutputBytes), maxPerLineOutputBytes)
    }

    public static func totalOutputBudgetBytes(for config: EffectivePreviewConfig) -> Int {
        let clampedInput = max(0, config.maxSizeBytes)
        let scaled = clampedInput > maxTotalOutputBytes / 4 ? maxTotalOutputBytes : clampedInput * 4
        return min(max(scaled, minTotalOutputBytes), maxTotalOutputBytes)
    }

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
        var remainingOutputBudget = totalOutputBudgetBytes(for: config)

        for line in head.lines {
            if line.truncatedByLineLimit || line.truncatedBySizeLimit {
                truncatedLineCount += 1
            }

            if remainingOutputBudget == 0 {
                let raw = String(decoding: line.data, as: UTF8.self)
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: raw,
                        isValidJSON: false,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit,
                        fellBackByOutputLimit: true
                    )
                )
                continue
            }

            let perLineCap = defaultMaxOutputBytes(forLineByteCount: line.data.count)
            let lineBudget = min(perLineCap, remainingOutputBudget)

            switch formatSingleJSONResult(data: line.data, indent: config.indent, maxOutputBytes: lineBudget) {
            case .formatted(let formatted):
                remainingOutputBudget = max(0, remainingOutputBudget - formatted.utf8.count)
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: formatted,
                        isValidJSON: true,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit,
                        fellBackByOutputLimit: false
                    )
                )
            case .outputLimitExceeded:
                let raw = String(decoding: line.data, as: UTF8.self)
                remainingOutputBudget = max(0, remainingOutputBudget - raw.utf8.count)
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: raw,
                        isValidJSON: false,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit,
                        fellBackByOutputLimit: true
                    )
                )
            case .invalidJSON:
                if !line.truncatedByLineLimit && !line.truncatedBySizeLimit {
                    invalidCount += 1
                }
                let raw = String(decoding: line.data, as: UTF8.self)
                remainingOutputBudget = max(0, remainingOutputBudget - raw.utf8.count)
                records.append(
                    FormattedJSONLine(
                        lineNumber: line.lineNumber,
                        text: raw,
                        isValidJSON: false,
                        truncatedByLineLimit: line.truncatedByLineLimit,
                        truncatedBySizeLimit: line.truncatedBySizeLimit,
                        fellBackByOutputLimit: false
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
    /// Returns `nil` if input is not valid JSON or if pretty-printed output exceeds `maxOutputBytes`.
    public static func formatSingleJSON(
        data: Data,
        indent: Int = 4,
        maxOutputBytes: Int? = nil
    ) -> String? {
        if case .formatted(let formatted) = formatSingleJSONResult(
            data: data,
            indent: indent,
            maxOutputBytes: maxOutputBytes
        ) {
            return formatted
        }
        return nil
    }

    public static func formatSingleJSONResult(
        data: Data,
        indent: Int = 4,
        maxOutputBytes: Int? = nil
    ) -> SingleJSONFormatResult {
        guard !data.isEmpty else { return .invalidJSON }
        let budget = maxOutputBytes ?? defaultMaxOutputBytes(forLineByteCount: data.count)
        return data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var parser = SinglePassJSONFormatter(
                bytes: bytes,
                indentWidth: max(0, indent),
                maxOutputBytes: max(0, budget)
            )
            return parser.run()
        }
    }
}

private struct SinglePassJSONFormatter {
    private static let maxDepth: Int = 64
    private static let maxCachedIndentSpaces: Int = (maxDepth + 1) * 4
    private static let indentSpaces: String = String(repeating: " ", count: maxCachedIndentSpaces)
    private static let indentSlices: [Substring] = {
        var slices: [Substring] = []
        slices.reserveCapacity(maxCachedIndentSpaces + 1)
        let start = indentSpaces.startIndex
        var current = start
        slices.append(indentSpaces[start..<start])
        for _ in 0..<maxCachedIndentSpaces {
            current = indentSpaces.index(after: current)
            slices.append(indentSpaces[start..<current])
        }
        return slices
    }()
    private static let trueBytes: [UInt8] = [0x74, 0x72, 0x75, 0x65]        // "true"
    private static let falseBytes: [UInt8] = [0x66, 0x61, 0x6C, 0x73, 0x65] // "false"
    private static let nullBytes: [UInt8] = [0x6E, 0x75, 0x6C, 0x6C]        // "null"

    private let bytes: UnsafeBufferPointer<UInt8>
    private var idx: Int = 0
    private let indentWidth: Int
    private let maxOutputBytes: Int
    private var output: String = ""
    private var outputByteCount: Int = 0
    private var exceededOutputLimit: Bool = false

    init(bytes: UnsafeBufferPointer<UInt8>, indentWidth: Int, maxOutputBytes: Int) {
        self.bytes = bytes
        self.indentWidth = indentWidth
        self.maxOutputBytes = maxOutputBytes
        let initialCapacity = min(maxOutputBytes, bytes.count + bytes.count / 2)
        if initialCapacity > 0 {
            self.output.reserveCapacity(initialCapacity)
        }
    }

    mutating func run() -> SingleJSONFormatResult {
        skipWhitespace()
        guard idx < bytes.count else { return .invalidJSON }
        guard parseValue(depth: 0) else {
            return exceededOutputLimit ? .outputLimitExceeded : .invalidJSON
        }
        skipWhitespace()
        guard idx == bytes.count else { return .invalidJSON }
        return .formatted(output)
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

    private mutating func append(_ string: String) -> Bool {
        let added = string.utf8.count
        guard added <= maxOutputBytes - outputByteCount else {
            exceededOutputLimit = true
            return false
        }
        output.append(string)
        outputByteCount += added
        return true
    }

    private mutating func append(scalar: UnicodeScalar) -> Bool {
        let added = scalar.utf8.count
        guard added <= maxOutputBytes - outputByteCount else {
            exceededOutputLimit = true
            return false
        }
        output.unicodeScalars.append(scalar)
        outputByteCount += added
        return true
    }

    private mutating func appendIndent(_ depth: Int) -> Bool {
        guard indentWidth > 0 && depth > 0 else { return true }
        let spaceCount = depth * indentWidth
        guard spaceCount <= maxOutputBytes - outputByteCount else {
            exceededOutputLimit = true
            return false
        }
        if spaceCount < Self.indentSlices.count {
            output.append(contentsOf: Self.indentSlices[spaceCount])
        } else {
            output.append(String(repeating: " ", count: spaceCount))
        }
        outputByteCount += spaceCount
        return true
    }

    private mutating func appendUTF8Slice(from start: Int, to end: Int) -> Bool {
        guard start < end else { return true }
        let added = end - start
        guard added <= maxOutputBytes - outputByteCount else {
            exceededOutputLimit = true
            return false
        }
        let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
        output.append(String(decoding: slice, as: UTF8.self))
        outputByteCount += added
        return true
    }

    private mutating func parseValue(depth: Int) -> Bool {
        guard depth <= Self.maxDepth else { return false }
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
            return parseLiteral(Self.trueBytes, text: "true")
        case 0x66: // 'f'
            return parseLiteral(Self.falseBytes, text: "false")
        case 0x6E: // 'n'
            return parseLiteral(Self.nullBytes, text: "null")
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
            return append("{}")
        }

        guard append("{\n") else { return false }
        var first = true

        while true {
            skipWhitespace()
            guard idx < bytes.count else { return false }
            if !first {
                guard append(",\n") else { return false }
            }
            first = false

            guard appendIndent(depth + 1) else { return false }
            guard bytes[idx] == 0x22 else { return false }
            guard parseString() else { return false }

            skipWhitespace()
            guard idx < bytes.count && bytes[idx] == 0x3A else { return false } // ':'
            idx += 1
            guard append(": ") else { return false }

            guard parseValue(depth: depth + 1) else { return false }

            skipWhitespace()
            guard idx < bytes.count else { return false }
            if bytes[idx] == 0x2C { // ','
                idx += 1
                continue
            } else if bytes[idx] == 0x7D { // '}'
                idx += 1
                guard append("\n") else { return false }
                guard appendIndent(depth) else { return false }
                return append("}")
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
            return append("[]")
        }

        guard append("[\n") else { return false }
        var first = true

        while true {
            skipWhitespace()
            guard idx < bytes.count else { return false }
            if !first {
                guard append(",\n") else { return false }
            }
            first = false

            guard appendIndent(depth + 1) else { return false }
            guard parseValue(depth: depth + 1) else { return false }

            skipWhitespace()
            guard idx < bytes.count else { return false }
            if bytes[idx] == 0x2C { // ','
                idx += 1
                continue
            } else if bytes[idx] == 0x5D { // ']'
                idx += 1
                guard append("\n") else { return false }
                guard appendIndent(depth) else { return false }
                return append("]")
            } else {
                return false
            }
        }
    }

    private mutating func parseString() -> Bool {
        guard idx < bytes.count && bytes[idx] == 0x22 else { return false }
        idx += 1 // consume opening '"'
        guard append("\"") else { return false }
        var runStart = idx

        while idx < bytes.count {
            let b = bytes[idx]
            if b == 0x22 { // closing '"'
                guard appendUTF8Slice(from: runStart, to: idx) else { return false }
                idx += 1
                return append("\"")
            } else if b == 0x5C { // '\'
                guard appendUTF8Slice(from: runStart, to: idx) else { return false }
                idx += 1
                guard idx < bytes.count else { return false }
                let esc = bytes[idx]
                idx += 1
                switch esc {
                case 0x22:
                    guard append("\\\"") else { return false }
                case 0x5C:
                    guard append("\\\\") else { return false }
                case 0x2F:
                    guard append("/") else { return false } // unescape \/ -> /
                case 0x62:
                    guard append("\\b") else { return false }
                case 0x66:
                    guard append("\\f") else { return false }
                case 0x6E:
                    guard append("\\n") else { return false }
                case 0x72:
                    guard append("\\r") else { return false }
                case 0x74:
                    guard append("\\t") else { return false }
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
                                guard append(scalar: scalar) else { return false }
                            } else {
                                return false
                            }
                        } else {
                            guard append(String(format: "\\u%04x", codeUnit)) else { return false }
                        }
                    } else if (0xDC00...0xDFFF).contains(codeUnit) {
                        guard append(String(format: "\\u%04x", codeUnit)) else { return false }
                    } else {
                        guard appendDecodedScalar(codeUnit) else { return false }
                    }
                default:
                    return false
                }
                runStart = idx
            } else if b < 0x20 {
                return false
            } else if b < 0x80 {
                idx += 1
            } else {
                guard let seqLen = validUTF8SequenceLength(at: idx) else { return false }
                idx += seqLen
            }
        }
        return false
    }

    private func validUTF8SequenceLength(at start: Int) -> Int? {
        let b0 = bytes[start]
        if b0 >= 0xC2 && b0 <= 0xDF {
            guard start + 2 <= bytes.count else { return nil }
            let b1 = bytes[start + 1]
            guard (b1 & 0xC0) == 0x80 else { return nil }
            return 2
        } else if b0 >= 0xE0 && b0 <= 0xEF {
            guard start + 3 <= bytes.count else { return nil }
            let b1 = bytes[start + 1]
            let b2 = bytes[start + 2]
            guard (b2 & 0xC0) == 0x80 else { return nil }
            if b0 == 0xE0 {
                guard b1 >= 0xA0 && b1 <= 0xBF else { return nil }
            } else if b0 == 0xED {
                guard b1 >= 0x80 && b1 <= 0x9F else { return nil }
            } else {
                guard (b1 & 0xC0) == 0x80 else { return nil }
            }
            return 3
        } else if b0 >= 0xF0 && b0 <= 0xF4 {
            guard start + 4 <= bytes.count else { return nil }
            let b1 = bytes[start + 1]
            let b2 = bytes[start + 2]
            let b3 = bytes[start + 3]
            guard (b2 & 0xC0) == 0x80, (b3 & 0xC0) == 0x80 else { return nil }
            if b0 == 0xF0 {
                guard b1 >= 0x90 && b1 <= 0xBF else { return nil }
            } else if b0 == 0xF4 {
                guard b1 >= 0x80 && b1 <= 0x8F else { return nil }
            } else {
                guard (b1 & 0xC0) == 0x80 else { return nil }
            }
            return 4
        } else {
            return nil
        }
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

    private mutating func appendDecodedScalar(_ codeUnit: UInt16) -> Bool {
        switch codeUnit {
        case 0x22: return append("\\\"")
        case 0x5C: return append("\\\\")
        case 0x08: return append("\\b")
        case 0x0C: return append("\\f")
        case 0x0A: return append("\\n")
        case 0x0D: return append("\\r")
        case 0x09: return append("\\t")
        case 0x00..<0x20, 0x7F:
            return append(String(format: "\\u%04x", codeUnit))
        default:
            if let scalar = UnicodeScalar(codeUnit) {
                return append(scalar: scalar)
            } else {
                return append(String(format: "\\u%04x", codeUnit))
            }
        }
    }

    private mutating func parseLiteral(_ expectedBytes: [UInt8], text: String) -> Bool {
        guard idx + expectedBytes.count <= bytes.count else { return false }
        for i in 0..<expectedBytes.count {
            if bytes[idx + i] != expectedBytes[i] {
                return false
            }
        }
        idx += expectedBytes.count
        return append(text)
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

        return appendUTF8Slice(from: start, to: idx)
    }
}
