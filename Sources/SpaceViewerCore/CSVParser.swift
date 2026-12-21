import CoreFoundation
import Foundation

public struct CSVCell: Sendable, Equatable {
    public let displayText: String
    public let fullText: String?
    public let isTruncated: Bool

    public init(displayText: String, fullText: String? = nil, isTruncated: Bool = false) {
        self.displayText = displayText
        self.fullText = fullText
        self.isTruncated = isTruncated
    }
}

public struct CSVPreviewData: Sendable, Equatable {
    public let fileName: String
    public let sourceDescription: String?
    public let encodingName: String
    public let delimiter: Character
    public let headers: [CSVCell]?
    public let rows: [[CSVCell]]
    public let displayedColumnCount: Int
    public let totalDetectedColumns: Int
    public let bytesRead: Int
    public let totalFileSize: UInt64
    public let totalSizeLabelPrefix: String
    public let stoppedByLineLimit: Bool
    public let stoppedBySizeLimit: Bool
    public let hasMoreData: Bool

    public var isEmpty: Bool {
        headers == nil && rows.isEmpty
    }
}

public enum CSVParser {
    public static func parse(
        head: HeadBytesResult,
        fileName: String,
        isTSV: Bool = false,
        config: EffectivePreviewConfig = SpaceViewerConfig.default.effective(),
        maxColumns: Int = SpaceViewerConstants.defaultCSVMaxColumns,
        maxCellChars: Int = SpaceViewerConstants.defaultCSVMaxCellChars,
        firstRowIsHeader: Bool = true,
        sourceDescription: String? = nil,
        displayTotalSize: UInt64? = nil,
        totalSizeLabelPrefix: String = "total"
    ) -> CSVPreviewData {
        let (decodedText, encodingName) = decodeText(head.data, truncatedAtEnd: head.truncatedBySizeLimit)
        let delimiter: Character = isTSV ? "\t" : detectDelimiter(in: decodedText)

        let colLimit = max(1, maxColumns)
        let cellLimit = max(16, maxCellChars)
        let headerCount = firstRowIsHeader ? 1 : 0
        let maxRawRows = config.maxLines + headerCount

        let parsed = parseRFC4180(
            text: decodedText,
            delimiter: delimiter,
            maxRows: maxRawRows,
            maxColumns: colLimit,
            maxCellChars: cellLimit,
            bufferWasTruncated: head.truncatedBySizeLimit
        )

        let headers: [CSVCell]?
        let dataRows: [[CSVCell]]
        if firstRowIsHeader, let first = parsed.rows.first {
            headers = first
            dataRows = Array(parsed.rows.dropFirst())
        } else {
            headers = nil
            dataRows = parsed.rows
        }

        let displayedCols = min(parsed.maxDetectedColumns, colLimit)

        return CSVPreviewData(
            fileName: fileName,
            sourceDescription: sourceDescription,
            encodingName: encodingName,
            delimiter: delimiter,
            headers: headers,
            rows: dataRows,
            displayedColumnCount: displayedCols,
            totalDetectedColumns: parsed.maxDetectedColumns,
            bytesRead: head.bytesRead,
            totalFileSize: displayTotalSize ?? head.totalFileSize,
            totalSizeLabelPrefix: totalSizeLabelPrefix,
            stoppedByLineLimit: parsed.hitRowLimit,
            stoppedBySizeLimit: head.truncatedBySizeLimit && !parsed.hitRowLimit,
            hasMoreData: parsed.hitRowLimit || head.truncatedBySizeLimit
        )
    }

    static func decodeText(_ rawData: Data, truncatedAtEnd: Bool) -> (String, String) {
        if rawData.isEmpty {
            return ("", "UTF-8")
        }

        // Strip UTF-8 BOM if present
        if rawData.count >= 3 {
            let start = rawData.startIndex
            if rawData[start] == 0xEF && rawData[start + 1] == 0xBB && rawData[start + 2] == 0xBF {
                let withoutBOM = rawData.dropFirst(3)
                let sliced = truncatedAtEnd
                    ? StreamReader.trimIncompleteUTF8Tail(withoutBOM)
                    : withoutBOM
                if let str = String(data: sliced, encoding: .utf8) {
                    return (str, "UTF-8")
                }
            }
        }

        // Check UTF-16 BOM
        if rawData.count >= 2 {
            let start = rawData.startIndex
            if (rawData[start] == 0xFF && rawData[start + 1] == 0xFE)
                || (rawData[start] == 0xFE && rawData[start + 1] == 0xFF) {
                let usable = (truncatedAtEnd && rawData.count % 2 == 1) ? rawData.dropLast() : rawData
                if let str = String(data: usable, encoding: .utf16) {
                    return (str, "UTF-16")
                }
            }
        }

        // Try strict UTF-8
        let utf8Candidate = truncatedAtEnd ? StreamReader.trimIncompleteUTF8Tail(rawData) : rawData
        if let str = String(data: utf8Candidate, encoding: .utf8) {
            return (str, "UTF-8")
        }

        // Fallback to GB18030 (superset of GBK / GB2312, common for Chinese Excel exports)
        let gbEncodingRaw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let gbEncoding = String.Encoding(rawValue: gbEncodingRaw)
        for trimCount in 0...(truncatedAtEnd ? min(3, rawData.count) : 0) {
            let candidate = trimCount == 0 ? rawData : rawData.dropLast(trimCount)
            if let str = String(data: candidate, encoding: gbEncoding) {
                return (str, "GB18030/GBK")
            }
        }

        return (String(decoding: utf8Candidate, as: UTF8.self), "UTF-8")
    }

    static func detectDelimiter(in text: String) -> Character {
        var inQuotes = false
        var commaCount = 0
        var tabCount = 0
        var semicolonCount = 0
        var scanned = 0

        for ch in text {
            scanned += 1
            if scanned > 4096 { break }
            if ch == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if ch == "\n" || ch == "\r" {
                    if commaCount > 0 || tabCount > 0 || semicolonCount > 0 {
                        break
                    }
                } else if ch == "," {
                    commaCount += 1
                } else if ch == "\t" {
                    tabCount += 1
                } else if ch == ";" {
                    semicolonCount += 1
                }
            }
        }

        if commaCount > 0 { return "," }
        if tabCount > 0 && tabCount >= semicolonCount { return "\t" }
        if semicolonCount > 0 { return ";" }
        return ","
    }

    private struct RawParseResult {
        let rows: [[CSVCell]]
        let maxDetectedColumns: Int
        let hitRowLimit: Bool
    }

    private static func parseRFC4180(
        text: String,
        delimiter: Character,
        maxRows: Int,
        maxColumns: Int,
        maxCellChars: Int,
        bufferWasTruncated: Bool
    ) -> RawParseResult {
        var rows: [[CSVCell]] = []
        rows.reserveCapacity(min(maxRows, 256))

        var currentRow: [CSVCell] = []
        currentRow.reserveCapacity(min(maxColumns, 32))
        var currentRowTotalCols = 0
        var maxDetectedColumns = 0
        var hitRowLimit = false

        var fieldBuffer = String()
        fieldBuffer.reserveCapacity(128)
        let maxStoredFullChars = min(max(maxCellChars * 4, 2000), 4000)
        var fieldCharCount = 0
        var fieldWasClippedAtStorageCap = false
        var inQuotes = false
        var atFieldStart = true
        var lastRowEndedWithNewline = false

        func commitField() {
            currentRowTotalCols += 1
            if currentRow.count < maxColumns {
                if fieldCharCount > maxCellChars {
                    let preview = String(fieldBuffer.prefix(maxCellChars))
                    let full = fieldWasClippedAtStorageCap ? (fieldBuffer + "…") : fieldBuffer
                    currentRow.append(CSVCell(displayText: preview, fullText: full, isTruncated: true))
                } else {
                    currentRow.append(CSVCell(displayText: fieldBuffer, fullText: nil, isTruncated: false))
                }
            }
            fieldBuffer.removeAll(keepingCapacity: true)
            fieldCharCount = 0
            fieldWasClippedAtStorageCap = false
            atFieldStart = true
        }

        func commitRow() {
            if currentRowTotalCols > maxDetectedColumns {
                maxDetectedColumns = currentRowTotalCols
            }
            rows.append(currentRow)
            currentRow = []
            currentRow.reserveCapacity(min(maxColumns, 32))
            currentRowTotalCols = 0
        }

        func appendSlice(_ slice: Substring) {
            guard !slice.isEmpty, currentRow.count < maxColumns else { return }
            if fieldCharCount >= maxStoredFullChars {
                fieldWasClippedAtStorageCap = true
                if fieldCharCount <= maxCellChars {
                    fieldCharCount += slice.count
                }
                return
            }
            let remaining = maxStoredFullChars - fieldCharCount
            var idx = slice.startIndex
            var taken = 0
            while idx < slice.endIndex && taken < remaining {
                idx = slice.index(after: idx)
                taken += 1
            }
            fieldBuffer.append(contentsOf: slice[..<idx])
            fieldCharCount += taken
            if idx < slice.endIndex {
                fieldWasClippedAtStorageCap = true
                if fieldCharCount <= maxCellChars {
                    fieldCharCount += slice[idx...].count
                }
            }
        }

        func appendQuote() {
            guard currentRow.count < maxColumns else { return }
            if fieldCharCount < maxStoredFullChars {
                fieldBuffer.append("\"")
                fieldCharCount += 1
            } else {
                fieldWasClippedAtStorageCap = true
                if fieldCharCount <= maxCellChars {
                    fieldCharCount += 1
                }
            }
        }

        if let delimByte = delimiter.asciiValue {
            let quoteByte: UInt8 = 0x22
            let crByte: UInt8 = 0x0D
            let lfByte: UInt8 = 0x0A
            let utf8 = text.utf8
            var i = utf8.startIndex
            let end = utf8.endIndex

            while i < end {
                let b = utf8[i]
                if inQuotes {
                    if b == quoteByte {
                        let next = utf8.index(after: i)
                        if next < end && utf8[next] == quoteByte {
                            appendQuote()
                            i = utf8.index(after: next)
                        } else {
                            inQuotes = false
                            i = next
                        }
                    } else {
                        let runStart = i
                        i = utf8.index(after: i)
                        while i < end && utf8[i] != quoteByte {
                            i = utf8.index(after: i)
                        }
                        if currentRow.count < maxColumns {
                            appendSlice(text[runStart..<i])
                        }
                    }
                } else {
                    if atFieldStart && b == quoteByte {
                        inQuotes = true
                        atFieldStart = false
                        i = utf8.index(after: i)
                    } else if b == delimByte {
                        commitField()
                        i = utf8.index(after: i)
                    } else if b == crByte || b == lfByte {
                        commitField()
                        commitRow()
                        lastRowEndedWithNewline = true

                        var next = utf8.index(after: i)
                        if b == crByte && next < end && utf8[next] == lfByte {
                            next = utf8.index(after: next)
                        }
                        i = next

                        if rows.count >= maxRows {
                            if i < end {
                                hitRowLimit = true
                            }
                            break
                        }
                    } else {
                        atFieldStart = false
                        lastRowEndedWithNewline = false
                        let runStart = i
                        i = utf8.index(after: i)
                        while i < end {
                            let cur = utf8[i]
                            if cur == delimByte || cur == crByte || cur == lfByte {
                                break
                            }
                            i = utf8.index(after: i)
                        }
                        if currentRow.count < maxColumns {
                            appendSlice(text[runStart..<i])
                        }
                    }
                }
            }
        } else {
            let scalars = text.unicodeScalars
            let delimScalars = delimiter.unicodeScalars
            let quoteScalar: Unicode.Scalar = "\""
            let crScalar: Unicode.Scalar = "\r"
            let lfScalar: Unicode.Scalar = "\n"

            func matchDelimiter(at index: String.UnicodeScalarView.Index) -> String.UnicodeScalarView.Index? {
                var cur = index
                for expected in delimScalars {
                    guard cur < scalars.endIndex && scalars[cur] == expected else {
                        return nil
                    }
                    cur = scalars.index(after: cur)
                }
                return cur
            }

            var i = scalars.startIndex
            let end = scalars.endIndex

            while i < end {
                let sc = scalars[i]
                if inQuotes {
                    if sc == quoteScalar {
                        let next = scalars.index(after: i)
                        if next < end && scalars[next] == quoteScalar {
                            appendQuote()
                            i = scalars.index(after: next)
                        } else {
                            inQuotes = false
                            i = next
                        }
                    } else {
                        let runStart = i
                        i = scalars.index(after: i)
                        while i < end && scalars[i] != quoteScalar {
                            i = scalars.index(after: i)
                        }
                        if currentRow.count < maxColumns {
                            appendSlice(text[runStart..<i])
                        }
                    }
                } else {
                    if atFieldStart && sc == quoteScalar {
                        inQuotes = true
                        atFieldStart = false
                        i = scalars.index(after: i)
                    } else if let afterDelim = matchDelimiter(at: i) {
                        commitField()
                        i = afterDelim
                    } else if sc == crScalar || sc == lfScalar {
                        commitField()
                        commitRow()
                        lastRowEndedWithNewline = true

                        var next = scalars.index(after: i)
                        if sc == crScalar && next < end && scalars[next] == lfScalar {
                            next = scalars.index(after: next)
                        }
                        i = next

                        if rows.count >= maxRows {
                            if i < end {
                                hitRowLimit = true
                            }
                            break
                        }
                    } else {
                        atFieldStart = false
                        lastRowEndedWithNewline = false
                        let runStart = i
                        i = scalars.index(after: i)
                        while i < end {
                            let cur = scalars[i]
                            if cur == crScalar || cur == lfScalar || matchDelimiter(at: i) != nil {
                                break
                            }
                            i = scalars.index(after: i)
                        }
                        if currentRow.count < maxColumns {
                            appendSlice(text[runStart..<i])
                        }
                    }
                }
            }
        }

        if !hitRowLimit && (!atFieldStart || !currentRow.isEmpty || inQuotes) {
            if bufferWasTruncated && !rows.isEmpty {
                // Drop incomplete trailing row caused by byte-budget truncation
            } else {
                commitField()
                commitRow()
            }
        } else if !hitRowLimit && !lastRowEndedWithNewline && rows.isEmpty && !text.isEmpty {
            commitField()
            commitRow()
        }

        return RawParseResult(
            rows: rows,
            maxDetectedColumns: maxDetectedColumns,
            hitRowLimit: hitRowLimit
        )
    }
}
