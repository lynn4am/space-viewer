import Foundation

public struct PreviewCanvasSize: Sendable, Equatable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public enum PreviewSizeEstimator {
    public static let errorSize = PreviewCanvasSize(width: 460, height: 240)
    public static let emptySize = PreviewCanvasSize(width: 420, height: 240)

    public static func jsonlFontSize(for config: EffectivePreviewConfig) -> Int {
        max(11, config.fontSize - 1)
    }

    public static func csvFontSize(for config: EffectivePreviewConfig) -> Int {
        max(10, config.fontSize - 2)
    }

    public static func archiveAutoOpenDepth(for data: ArchivePreviewData) -> Int {
        let totalVisible = data.fileCount + data.folderCount
        if totalVisible <= 120 {
            return Int.max
        } else if data.nodes.count == 1 && data.nodes[0].isDirectory {
            return 2
        } else {
            return 1
        }
    }

    // MARK: - CSV

    public static func estimateCSV(_ parsed: CSVPreviewData) -> PreviewCanvasSize {
        if parsed.isEmpty {
            return emptySize
        }

        let colCount = max(parsed.displayedColumnCount, 1)
        var colWidths = [Double](repeating: 48.0, count: colCount)

        func measureCell(_ text: String) -> Double {
            measureProportional(text, fontSize: 11.0) + 13.0
        }

        if let headers = parsed.headers {
            for idx in 0..<min(colCount, headers.count) {
                colWidths[idx] = max(colWidths[idx], measureCell(headers[idx].displayText))
            }
        }
        for row in parsed.rows.prefix(40) {
            for idx in 0..<min(colCount, row.count) {
                colWidths[idx] = max(colWidths[idx], measureCell(row[idx].displayText))
            }
        }

        let estimatedTableWidth = colWidths.reduce(0, +) + 34.0
        let width = clamp(estimatedTableWidth, min: 420.0, max: 1060.0)
        let totalRows = parsed.rows.count + (parsed.headers != nil ? 1 : 0)
        let estimatedHeight = Double(totalRows) * 20.0 + 72.0
        let height = clamp(estimatedHeight, min: 420.0, max: 880.0)
        return PreviewCanvasSize(width: width.rounded(), height: height.rounded())
    }

    // MARK: - JSONL

    public static func estimateJSONL(
        _ parsed: JSONLPreviewData,
        config: EffectivePreviewConfig
    ) -> PreviewCanvasSize {
        if parsed.records.isEmpty {
            return emptySize
        }

        let fontPx = Double(jsonlFontSize(for: config))
        let lineHeight = fontPx * 1.48
        let maxWidthSampleLines = 220

        var sampledLineWidths: [Double] = []
        sampledLineWidths.reserveCapacity(min(220, parsed.records.count * 12))
        var maxLinePx = 0.0
        var fallbackCount = 0
        var stoppedSamplingEarly = false

        for record in parsed.records {
            if !record.isValidJSON || record.truncatedByLineLimit || record.truncatedBySizeLimit || record.fellBackByOutputLimit {
                fallbackCount += 1
            }

            let text = record.text
            var lineStart = text.startIndex
            while true {
                if sampledLineWidths.count >= maxWidthSampleLines {
                    stoppedSamplingEarly = true
                    break
                }

                let newlineIdx = text[lineStart..<text.endIndex].firstIndex(of: "\n")
                let lineEnd = newlineIdx ?? text.endIndex
                let w = measureMonospace(text[lineStart..<lineEnd], fontSize: fontPx)
                sampledLineWidths.append(w)
                if w > maxLinePx {
                    maxLinePx = w
                }

                if let newlineIdx {
                    lineStart = text.index(after: newlineIdx)
                } else {
                    break
                }
            }
            if stoppedSamplingEarly {
                break
            }
        }

        // Outer padding (16 * 2) + scrollbar allowance (18) + gentle breathing (14)
        let horizontalChrome = 64.0
        let width = clamp(maxLinePx + horizontalChrome, min: 460.0, max: 960.0)
        let innerTextWidth = max(240.0, width - 48.0)

        var visualLines = 0
        for linePx in sampledLineWidths {
            visualLines += max(1, Int(ceil(linePx / innerTextWidth)))
        }
        if stoppedSamplingEarly {
            visualLines += 60
        }

        let hasFootnote = parsed.hasMoreData || parsed.sourceDescription != nil
        let verticalChrome = 30.0 + 44.0
            + Double(min(fallbackCount, 10)) * 28.0
            + (hasFootnote ? 36.0 : 0.0)
        let estimatedHeight = Double(visualLines) * lineHeight + verticalChrome
        let height = clamp(estimatedHeight, min: 260.0, max: 880.0)
        return PreviewCanvasSize(width: width.rounded(), height: height.rounded())
    }

    // MARK: - Markdown

    public static func estimateMarkdown(_ parsed: MarkdownPreviewData) -> PreviewCanvasSize {
        if parsed.isEmpty {
            return emptySize
        }

        if parsed.usedPlainTextFallback {
            let plain = stripHTMLTagsForMetrics(parsed.bodyHTML, byteLimit: 16_384)
            let lines = plain.split(separator: "\n", omittingEmptySubsequences: false)
            var maxLinePx = 0.0
            for line in lines.prefix(120) {
                maxLinePx = max(maxLinePx, measureMonospace(line, fontSize: 12.0))
            }
            let width = clamp(maxLinePx + 64.0, min: 480.0, max: 860.0)
            let innerWidth = max(280.0, width - 56.0)
            var visualLines = 0
            for line in lines.prefix(120) {
                let w = measureMonospace(line, fontSize: 12.0)
                visualLines += max(1, Int(ceil(w / innerWidth)))
            }
            if lines.count > 120 {
                visualLines += 60
            }
            let height = clamp(Double(visualLines) * 18.0 + 110.0, min: 280.0, max: 880.0)
            return PreviewCanvasSize(width: width.rounded(), height: height.rounded())
        }

        let metrics = scanMarkdownHTML(parsed.bodyHTML, byteLimit: 40_000)

        var frontmatterMaxPx = 0.0
        for entry in parsed.frontmatter {
            let valText = entry.tags.isEmpty ? entry.value : entry.tags.joined(separator: "  ")
            let rowPx = measureProportional(entry.key, fontSize: 12.0)
                + 24.0
                + measureProportional(valText, fontSize: 12.0)
                + 28.0
            frontmatterMaxPx = max(frontmatterMaxPx, rowPx)
        }

        // Standard prose reads best up to 760px; only widen up to 860px for wide code/tables.
        let proseDesired = max(metrics.maxProseBlockPx, frontmatterMaxPx) + 64.0
        let baseWidth = clamp(proseDesired, min: 500.0, max: 760.0)

        var wideDesired = baseWidth
        if metrics.maxCodeLinePx > 650.0 {
            wideDesired = max(wideDesired, metrics.maxCodeLinePx + 84.0)
        }
        if metrics.maxTableCols >= 4 || metrics.maxTableRowPx > 640.0 {
            let tableWidth = max(metrics.maxTableRowPx + Double(metrics.maxTableCols) * 20.0 + 68.0, 740.0)
            wideDesired = max(wideDesired, tableWidth)
        }
        let width = clamp(wideDesired, min: 500.0, max: 860.0)
        let innerWidth = max(320.0, width - 64.0)

        var estimatedHeight = 44.0 + 44.0 // outer padding + Quick Look titlebar/breathing
        if !parsed.frontmatter.isEmpty {
            estimatedHeight += 24.0 + Double(parsed.frontmatter.count) * 21.0 + 16.0
        }

        if metrics.truncatedScan {
            estimatedHeight = 880.0
        } else {
            estimatedHeight += Double(metrics.h1Count) * 48.0
            estimatedHeight += Double(metrics.h2Count) * 38.0
            estimatedHeight += Double(metrics.otherHeadingCount) * 30.0
            estimatedHeight += Double(metrics.hrCount) * 26.0
            estimatedHeight += Double(metrics.imgCardCount) * 70.0
            estimatedHeight += Double(metrics.calloutCount) * 24.0
            estimatedHeight += Double(metrics.codeBlockCount) * 34.0
            estimatedHeight += Double(metrics.codeLineCount) * 17.8
            estimatedHeight += Double(metrics.tableCount) * 22.0
            estimatedHeight += Double(metrics.tableRowCount) * 29.0

            for blockPx in metrics.proseBlockWidths {
                let lines = max(1, Int(ceil(blockPx / innerWidth)))
                estimatedHeight += Double(lines) * 21.6 + 9.0
            }
            if parsed.hasMoreData {
                estimatedHeight += 38.0
            }
        }

        let height = clamp(estimatedHeight, min: 280.0, max: 880.0)
        return PreviewCanvasSize(width: width.rounded(), height: height.rounded())
    }

    // MARK: - Archive Tree

    public static func estimateArchive(_ parsed: ArchivePreviewData) -> PreviewCanvasSize {
        if parsed.isHeaderEncrypted || parsed.isEmpty {
            return PreviewCanvasSize(width: 420, height: 220)
        }

        let autoOpenDepth = archiveAutoOpenDepth(for: parsed)
        let maxDepth = SpaceViewerConstants.defaultArchiveMaxDepth
        var visibleRows = 0
        var maxRowPx = 0.0
        var hasCollapsedFolders = false

        var stack: [(node: ArchiveTreeNode, depth: Int)] = []
        stack.reserveCapacity(min(parsed.nodes.count, 128))
        for node in parsed.nodes.reversed() {
            stack.append((node, 0))
        }

        while let (node, depth) = stack.popLast() {
            visibleRows += 1
            if visibleRows <= 140 {
                let indentPx = Double(depth) * 22.0
                let rowChromePx = 50.0 // caret(12) + gap(6) + icon(14) + gap(6) + row pad(12)
                var label = node.name
                if case .symlink(let target) = node.kind, let target, !target.isEmpty {
                    label += " → " + target
                }
                let labelPx = measureProportional(label, fontSize: 12.0)
                let sizePx: Double
                switch node.kind {
                case .directory:
                    sizePx = 12.0
                case .file:
                    sizePx = node.size != nil ? 74.0 : 12.0
                case .symlink:
                    sizePx = (node.size ?? 0) > 0 ? 74.0 : 12.0
                }
                let rowPx = indentPx + rowChromePx + labelPx + sizePx
                if rowPx > maxRowPx {
                    maxRowPx = rowPx
                }
            }

            if case .directory = node.kind, !node.children.isEmpty {
                if depth < autoOpenDepth && depth + 1 < maxDepth {
                    for child in node.children.reversed() {
                        stack.append((child, depth + 1))
                    }
                } else {
                    hasCollapsedFolders = true
                }
            }
        }

        let hasFootnote = parsed.singleStreamFilter != nil
            || parsed.stoppedByEntryLimit
            || parsed.stoppedByScanBudget
            || parsed.stoppedByNodeLimit
            || parsed.truncatedDepth
            || parsed.allEntriesEncrypted
            || parsed.encryptedFileCount > 0

        // Outer padding (14 * 2) + scrollbar (18) + breathing (16)
        let width = clamp(maxRowPx + 62.0, min: 440.0, max: 780.0)
        var estimatedHeight = Double(visibleRows) * 26.0
            + 26.0 // outer padding
            + 44.0 // Quick Look titlebar/breathing
            + (hasFootnote ? 36.0 : 0.0)
        if hasCollapsedFolders {
            estimatedHeight += 140.0
        }
        let height = clamp(estimatedHeight, min: 240.0, max: 880.0)
        return PreviewCanvasSize(width: width.rounded(), height: height.rounded())
    }

    // MARK: - Character Width Helpers

    private static func measureProportional(_ text: String, fontSize: Double) -> Double {
        let scale = fontSize / 11.0
        var px = 0.0
        for scalar in text.unicodeScalars {
            px += proportionalScalarWidth(scalar) * scale
        }
        return px
    }

    private static func proportionalScalarWidth(_ scalar: Unicode.Scalar) -> Double {
        if scalar.value > 0x2E7F {
            return 11.0
        }
        switch scalar {
        case "i", "l", "I", "j", "t", "f", "r", "1", "/", ".", ":", "-", "_", ",", " ", ";", "|", "(", ")", "'", "!":
            return 3.6
        case "m", "w", "M", "W", "A"..."Z":
            return 6.6
        default:
            return 5.5
        }
    }

    private static func measureMonospace<S: StringProtocol>(_ text: S, fontSize: Double) -> Double {
        let asciiAdvance = fontSize * 0.602
        var px = 0.0
        for scalar in text.unicodeScalars {
            if scalar == "\t" {
                px += asciiAdvance * 4.0
            } else if scalar.value > 0x2E7F {
                px += fontSize
            } else {
                px += asciiAdvance
            }
        }
        return px
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(Swift.max(value, lo), hi)
    }

    // MARK: - Markdown HTML Metrics Scanner

    private struct MarkdownHTMLMetrics {
        var proseBlockWidths: [Double] = []
        var maxProseBlockPx: Double = 0
        var maxCodeLinePx: Double = 0
        var codeBlockCount: Int = 0
        var codeLineCount: Int = 0
        var tableCount: Int = 0
        var tableRowCount: Int = 0
        var maxTableCols: Int = 0
        var maxTableRowPx: Double = 0
        var h1Count: Int = 0
        var h2Count: Int = 0
        var otherHeadingCount: Int = 0
        var hrCount: Int = 0
        var imgCardCount: Int = 0
        var calloutCount: Int = 0
        var truncatedScan: Bool = false
    }

    private static func scanMarkdownHTML(_ html: String, byteLimit: Int) -> MarkdownHTMLMetrics {
        var m = MarkdownHTMLMetrics()
        let utf8 = html.utf8
        let truncated = utf8.count > byteLimit
        m.truncatedScan = truncated
        let sliceEnd = truncated
            ? (utf8.index(utf8.startIndex, offsetBy: byteLimit, limitedBy: utf8.endIndex) ?? utf8.endIndex)
            : utf8.endIndex
        let text = String(decoding: utf8[utf8.startIndex..<sliceEnd], as: UTF8.self)

        var idx = text.startIndex
        let end = text.endIndex

        var inPre = false
        var inTable = false
        var inHeading = false
        var inFigure = false
        var inCodeLang = false
        var currentCodeLinePx = 0.0
        var currentProsePx = 0.0
        var currentRowCols = 0
        var currentRowPx = 0.0

        func flushProseBlock(recordHeight: Bool = true) {
            if currentProsePx > 0 {
                if recordHeight {
                    m.proseBlockWidths.append(currentProsePx)
                }
                if currentProsePx > m.maxProseBlockPx {
                    m.maxProseBlockPx = currentProsePx
                }
                currentProsePx = 0
            }
        }

        while idx < end {
            let ch = text[idx]
            if ch == "<" {
                let tagStart = text.index(after: idx)
                guard let tagClose = text[tagStart..<end].firstIndex(of: ">") else {
                    break
                }
                let rawTag = text[tagStart..<tagClose]
                idx = text.index(after: tagClose)

                let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }

                let isClosing = trimmed.hasPrefix("/")
                let body = isClosing ? trimmed.dropFirst() : trimmed[...]
                let nameEnd = body.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "/" }) ?? body.endIndex
                let tagName = body[..<nameEnd].lowercased()

                if !isClosing {
                    switch tagName {
                    case "h1":
                        flushProseBlock()
                        inHeading = true
                        m.h1Count += 1
                    case "h2":
                        flushProseBlock()
                        inHeading = true
                        m.h2Count += 1
                    case "h3", "h4", "h5", "h6":
                        flushProseBlock()
                        inHeading = true
                        m.otherHeadingCount += 1
                    case "hr":
                        flushProseBlock()
                        m.hrCount += 1
                    case "pre":
                        flushProseBlock()
                        inPre = true
                        m.codeBlockCount += 1
                        m.codeLineCount += 1
                        currentCodeLinePx = 0
                    case "table":
                        flushProseBlock()
                        inTable = true
                        m.tableCount += 1
                    case "tr":
                        if inTable {
                            m.tableRowCount += 1
                            currentRowCols = 0
                            currentRowPx = 0
                        }
                    case "th", "td":
                        if inTable {
                            currentRowCols += 1
                        }
                    case "figure":
                        flushProseBlock()
                        inFigure = true
                        m.imgCardCount += 1
                    case "aside":
                        flushProseBlock()
                        m.calloutCount += 1
                    case "div":
                        if rawTag.contains("code-lang") {
                            flushProseBlock()
                            inCodeLang = true
                        }
                    case "p", "li", "blockquote":
                        flushProseBlock()
                    case "br":
                        if !inPre && !inTable && !inHeading && !inFigure {
                            flushProseBlock()
                        }
                    default:
                        break
                    }
                } else {
                    switch tagName {
                    case "pre":
                        if currentCodeLinePx > m.maxCodeLinePx {
                            m.maxCodeLinePx = currentCodeLinePx
                        }
                        currentCodeLinePx = 0
                        inPre = false
                    case "table":
                        inTable = false
                    case "tr":
                        if inTable {
                            if currentRowCols > m.maxTableCols {
                                m.maxTableCols = currentRowCols
                            }
                            if currentRowPx > m.maxTableRowPx {
                                m.maxTableRowPx = currentRowPx
                            }
                        }
                    case "h1", "h2", "h3", "h4", "h5", "h6":
                        flushProseBlock(recordHeight: false)
                        inHeading = false
                    case "figure":
                        flushProseBlock(recordHeight: false)
                        inFigure = false
                    case "div":
                        if inCodeLang {
                            currentProsePx = 0
                            inCodeLang = false
                        }
                    case "p", "li", "blockquote":
                        flushProseBlock()
                    default:
                        break
                    }
                }
                continue
            }

            // Decode HTML entity as a single normal ASCII character for width estimation
            var scalarForWidth: Unicode.Scalar?
            if ch == "&" {
                let searchLimit = text.index(idx, offsetBy: 10, limitedBy: end) ?? end
                if let semi = text[idx..<searchLimit].firstIndex(of: ";") {
                    idx = text.index(after: semi)
                    scalarForWidth = "x"
                } else {
                    idx = text.index(after: idx)
                    scalarForWidth = "&"
                }
            } else {
                idx = text.index(after: idx)
                scalarForWidth = ch.unicodeScalars.first
            }

            guard let scalar = scalarForWidth else { continue }

            if inPre {
                if scalar == "\n" {
                    if currentCodeLinePx > m.maxCodeLinePx {
                        m.maxCodeLinePx = currentCodeLinePx
                    }
                    currentCodeLinePx = 0
                    m.codeLineCount += 1
                } else if scalar == "\t" {
                    currentCodeLinePx += 12.0 * 0.602 * 4.0
                } else if scalar.value > 0x2E7F {
                    currentCodeLinePx += 12.0
                } else {
                    currentCodeLinePx += 12.0 * 0.602
                }
            } else if inTable {
                if scalar != "\n" && scalar != "\r" {
                    currentRowPx += proportionalScalarWidth(scalar) * (12.5 / 11.0)
                }
            } else if !inFigure && !inCodeLang {
                if scalar != "\n" && scalar != "\r" {
                    let scale = inHeading ? (17.0 / 11.0) : (13.5 / 11.0)
                    currentProsePx += proportionalScalarWidth(scalar) * scale
                }
            }
        }

        flushProseBlock(recordHeight: !inHeading && !inFigure && !inCodeLang)
        if inPre && currentCodeLinePx > m.maxCodeLinePx {
            m.maxCodeLinePx = currentCodeLinePx
        }
        return m
    }

    private static func stripHTMLTagsForMetrics(_ html: String, byteLimit: Int) -> String {
        let utf8 = html.utf8
        let limitIdx = utf8.index(utf8.startIndex, offsetBy: byteLimit, limitedBy: utf8.endIndex) ?? utf8.endIndex
        let slice = String(decoding: utf8[utf8.startIndex..<limitIdx], as: UTF8.self)
        var out = String()
        out.reserveCapacity(slice.count)
        var insideTag = false
        for ch in slice {
            if ch == "<" {
                insideTag = true
            } else if ch == ">" {
                insideTag = false
            } else if !insideTag {
                out.append(ch)
            }
        }
        return out
    }
}
