import Foundation

public enum HTMLUtil {
    public static func escape(_ string: String) -> String {
        var result = String()
        result.reserveCapacity(string.utf8.count)
        for ch in string {
            switch ch {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            default: result.append(ch)
            }
        }
        return result
    }

    public static func formatByteSize(_ bytes: UInt64) -> String {
        let kb: Double = 1024
        let mb: Double = kb * 1024
        let gb: Double = mb * 1024
        let val = Double(bytes)
        if val >= gb {
            return String(format: "%.2f GB", val / gb)
        } else if val >= mb {
            return String(format: "%.1f MB", val / mb)
        } else if val >= kb {
            return String(format: "%.1f KB", val / kb)
        } else {
            return "\(bytes) B"
        }
    }
}

public enum HTMLRenderer {
    public static func renderJSONL(
        _ data: JSONLPreviewData,
        config: EffectivePreviewConfig
    ) -> String {
        var body = String()
        body.reserveCapacity(data.bytesRead * 2 + 1024)

        if data.records.isEmpty {
            if let src = data.sourceDescription {
                body.append("<div class=\"empty\"><div>Empty file</div><div class=\"sub\">\(HTMLUtil.escape(src))</div></div>")
            } else {
                body.append("<div class=\"empty\">Empty file</div>")
            }
        } else {
            body.append("<main class=\"content\">")
            var hasOpenPre = false

            for record in data.records {
                if record.isValidJSON && !record.truncatedByLineLimit && !record.truncatedBySizeLimit && !record.fellBackByOutputLimit {
                    if !hasOpenPre {
                        body.append("<pre class=\"code\">")
                        hasOpenPre = true
                    } else {
                        body.append("\n")
                    }
                    body.append(HTMLUtil.escape(record.text))
                } else {
                    if hasOpenPre {
                        body.append("</pre>")
                        hasOpenPre = false
                    }
                    let note: String
                    if record.truncatedBySizeLimit {
                        note = "Line \(record.lineNumber) · Truncated at size limit"
                    } else if record.truncatedByLineLimit {
                        note = "Line \(record.lineNumber) · Truncated (line too long)"
                    } else if record.fellBackByOutputLimit {
                        note = "Line \(record.lineNumber) · Raw text (format budget exceeded)"
                    } else {
                        note = "Line \(record.lineNumber) · Invalid JSON (raw text)"
                    }
                    body.append("<div class=\"fallback\">")
                    body.append("<div class=\"note\">\(HTMLUtil.escape(note))</div>")
                    body.append("<pre class=\"code\">\(HTMLUtil.escape(record.text))</pre>")
                    body.append("</div>")
                }
            }

            if hasOpenPre {
                body.append("</pre>")
            }

            var footnoteParts: [String] = []
            if let src = data.sourceDescription {
                footnoteParts.append(src)
            }
            if data.hasMoreData {
                let count = data.records.count
                let unit = count == 1 ? "record" : "records"
                let sizeInfo = "\(HTMLUtil.formatByteSize(data.totalFileSize)) \(data.totalSizeLabel)"
                if data.stoppedBySizeLimit {
                    footnoteParts.append("Showing first \(count) \(unit) (\(config.maxSizeKB) KB limit · \(sizeInfo))")
                } else if data.stoppedByLineLimit {
                    footnoteParts.append("Showing first \(count) \(unit) (\(config.maxLines)-line limit · \(sizeInfo))")
                } else {
                    footnoteParts.append("Previewing head only (\(sizeInfo))")
                }
            }
            if !footnoteParts.isEmpty {
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(footnoteParts.joined(separator: " · ")))</footer>")
            }

            body.append("</main>")
        }

        return wrapHTML(title: data.fileName, fontSize: config.fontSize, body: body)
    }

    public static func renderMarkdown(
        _ data: MarkdownPreviewData,
        config: EffectivePreviewConfig
    ) -> String {
        var body = String()
        body.reserveCapacity(data.bodyHTML.utf8.count + 2048)

        if data.isEmpty {
            body.append("<div class=\"empty\">Empty file</div>")
        } else {
            body.append("<article class=\"markdown\">")

            if !data.frontmatter.isEmpty {
                body.append("<section class=\"frontmatter\" aria-label=\"Document metadata\"><dl class=\"fm-grid\">")
                for entry in data.frontmatter {
                    body.append("<dt class=\"fm-key\">\(HTMLUtil.escape(entry.key))</dt>")
                    body.append("<dd class=\"fm-val\">")
                    if !entry.tags.isEmpty {
                        body.append("<span class=\"fm-tags\">")
                        for tag in entry.tags {
                            body.append("<span class=\"fm-tag\">\(HTMLUtil.escape(tag))</span>")
                        }
                        body.append("</span>")
                    } else {
                        body.append(HTMLUtil.escape(entry.value))
                    }
                    body.append("</dd>")
                }
                body.append("</dl></section>\n")
            }

            if data.usedPlainTextFallback {
                body.append("<div class=\"note fallback-banner\">Markdown parse fallback · Showing raw text</div>\n")
            }

            body.append(data.bodyHTML)

            if data.hasMoreData {
                let reason: String
                if data.stoppedBySizeLimit {
                    reason = "Showing first \(config.maxSizeKB) KB of \(HTMLUtil.formatByteSize(data.totalFileSize))"
                } else {
                    reason = "Previewing head only (\(HTMLUtil.formatByteSize(data.totalFileSize)) total)"
                }
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(reason))</footer>")
            }

            body.append("</article>")
        }

        return wrapMarkdownHTML(title: data.fileName, body: body)
    }

    public static func renderArchive(
        _ data: ArchivePreviewData,
        maxDepth: Int = SpaceViewerConstants.defaultArchiveMaxDepth,
        maxHTMLBytes: Int = SpaceViewerConstants.defaultArchiveMaxHTMLBytes
    ) -> String {
        let depthLimit = max(1, maxDepth)
        let byteBudget = max(1024, maxHTMLBytes)
        var body = String()
        let estimatedBytes = min(byteBudget, max(2048, (data.fileCount + data.folderCount) * 320))
        body.reserveCapacity(estimatedBytes)

        if data.isHeaderEncrypted {
            body.append(
                """
                <div class="empty">
                    <div>Encrypted archive</div>
                    <div class="sub">Directory listing is encrypted and cannot be previewed</div>
                </div>
                """
            )
        } else if data.isEmpty {
            if data.filteredNoiseCount > 0 {
                body.append(
                    """
                    <div class="empty">
                        <div>Empty archive</div>
                        <div class="sub">Only system metadata files (\(data.filteredNoiseCount) filtered)</div>
                    </div>
                    """
                )
            } else {
                body.append("<div class=\"empty\">Empty archive</div>")
            }
        } else {
            let totalVisible = data.fileCount + data.folderCount
            let autoOpenDepth = PreviewSizeEstimator.archiveAutoOpenDepth(for: data)

            body.append("<main class=\"archive\"><ul class=\"tree\">")
            let renderOutcome = appendArchiveNodesIteratively(
                data.nodes,
                autoOpenDepth: autoOpenDepth,
                maxDepth: depthLimit,
                maxHTMLBytes: byteBudget,
                to: &body
            )
            body.append("</ul>")

            var notes: [String] = []
            if let filter = data.singleStreamFilter {
                notes.append("Single-file \(filter) stream (\(HTMLUtil.formatByteSize(data.totalArchiveSize)) compressed)")
            } else if data.stoppedByEntryLimit {
                notes.append("Showing first \(totalVisible) items (entry limit · \(HTMLUtil.formatByteSize(data.totalArchiveSize)) archive)")
            } else if data.stoppedByScanBudget {
                let scanned = HTMLUtil.formatByteSize(UInt64(max(0, data.bytesScanned)))
                notes.append("Scanned first \(scanned) of compressed stream (\(HTMLUtil.formatByteSize(data.totalArchiveSize)) archive)")
            }

            if data.stoppedByNodeLimit {
                notes.append("Tree truncated at node limit (\(totalVisible) items)")
            }
            if data.truncatedDepth || renderOutcome.truncatedByDepth {
                notes.append("Deep paths collapsed at depth limit")
            }
            if renderOutcome.stoppedByByteBudget {
                notes.append("Preview truncated at HTML size limit")
            }

            if data.allEntriesEncrypted {
                notes.append("Encrypted archive")
            } else if data.encryptedFileCount > 0 {
                let unit = data.encryptedFileCount == 1 ? "file" : "files"
                notes.append("\(data.encryptedFileCount) encrypted \(unit) dimmed")
            }

            if !notes.isEmpty {
                let combined = notes.joined(separator: " · ")
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(combined))</footer>")
            }

            body.append("</main>")
        }

        return wrapArchiveHTML(title: data.fileName, body: body)
    }

    private static let archiveChevronSVG =
        "<svg class=\"caret-svg\" width=\"8\" height=\"8\" aria-hidden=\"true\"><use href=\"#sv-icon-chevron\"/></svg>"

    private static let archiveFolderSVG =
        "<svg class=\"icon icon-folder\" width=\"14\" height=\"14\" aria-hidden=\"true\"><use href=\"#sv-icon-folder\"/></svg>"

    private static let archiveFileSVG =
        "<svg class=\"icon icon-file\" width=\"14\" height=\"14\" aria-hidden=\"true\"><use href=\"#sv-icon-file\"/></svg>"

    private enum ArchiveRenderEvent {
        case open(node: ArchiveTreeNode, depth: Int)
        case closeFolder
    }

    private struct ArchiveRenderOutcome {
        let truncatedByDepth: Bool
        let stoppedByByteBudget: Bool
    }

    private static func appendArchiveNodesIteratively(
        _ rootNodes: [ArchiveTreeNode],
        autoOpenDepth: Int,
        maxDepth: Int,
        maxHTMLBytes: Int,
        to html: inout String
    ) -> ArchiveRenderOutcome {
        var stack: [ArchiveRenderEvent] = []
        stack.reserveCapacity(min(rootNodes.count, 128))
        for node in rootNodes.reversed() {
            stack.append(.open(node: node, depth: 0))
        }

        var openFolderCount = 0
        var truncatedByDepth = false
        var stoppedByByteBudget = false

        while let event = stack.popLast() {
            switch event {
            case .closeFolder:
                html.append("</ul></details></li>")
                openFolderCount -= 1

            case .open(let node, let depth):
                if html.utf8.count >= maxHTMLBytes {
                    stoppedByByteBudget = true
                    break
                }

                let encryptedClass = node.isEncrypted ? " is-encrypted" : ""
                let escapedName = HTMLUtil.escape(node.name)

                switch node.kind {
                case .directory:
                    if node.children.isEmpty {
                        html.append("<li class=\"tree-item\"><div class=\"row row-folder-empty\(encryptedClass)\">")
                        html.append("<span class=\"caret-spacer\" aria-hidden=\"true\"></span>")
                        html.append(archiveFolderSVG)
                        html.append("<span class=\"name\">\(escapedName)</span>")
                        html.append("</div></li>")
                    } else if depth + 1 >= maxDepth {
                        truncatedByDepth = true
                        html.append("<li class=\"tree-item\"><div class=\"row row-folder-empty\(encryptedClass)\">")
                        html.append("<span class=\"caret-spacer\" aria-hidden=\"true\"></span>")
                        html.append(archiveFolderSVG)
                        html.append("<span class=\"name\">\(escapedName)</span>")
                        html.append("</div></li>")
                    } else {
                        let openAttr = depth < autoOpenDepth ? " open" : ""
                        html.append("<li class=\"tree-item\"><details class=\"folder\(encryptedClass)\"\(openAttr)>")
                        html.append("<summary class=\"row row-folder\(encryptedClass)\">")
                        html.append("<span class=\"caret\">\(archiveChevronSVG)</span>")
                        html.append(archiveFolderSVG)
                        html.append("<span class=\"name\">\(escapedName)</span>")
                        html.append("</summary>")
                        html.append("<ul class=\"children\">")
                        openFolderCount += 1
                        stack.append(.closeFolder)
                        for child in node.children.reversed() {
                            stack.append(.open(node: child, depth: depth + 1))
                        }
                    }

                case .file:
                    html.append("<li class=\"tree-item\"><div class=\"row row-file\(encryptedClass)\">")
                    html.append("<span class=\"caret-spacer\" aria-hidden=\"true\"></span>")
                    html.append(archiveFileSVG)
                    html.append("<span class=\"name\">\(escapedName)</span>")
                    if let size = node.size {
                        html.append("<span class=\"size\">\(HTMLUtil.escape(HTMLUtil.formatByteSize(size)))</span>")
                    }
                    html.append("</div></li>")

                case .symlink(let target):
                    html.append("<li class=\"tree-item\"><div class=\"row row-file row-symlink\(encryptedClass)\">")
                    html.append("<span class=\"caret-spacer\" aria-hidden=\"true\"></span>")
                    html.append(archiveFileSVG)
                    html.append("<span class=\"name\">\(escapedName)")
                    if let target, !target.isEmpty {
                        html.append("<span class=\"symlink-target\"> → \(HTMLUtil.escape(target))</span>")
                    }
                    html.append("</span>")
                    if let size = node.size, size > 0 {
                        html.append("<span class=\"size\">\(HTMLUtil.escape(HTMLUtil.formatByteSize(size)))</span>")
                    }
                    html.append("</div></li>")
                }
            }

            if stoppedByByteBudget {
                break
            }
        }

        while openFolderCount > 0 {
            html.append("</ul></details></li>")
            openFolderCount -= 1
        }

        return ArchiveRenderOutcome(
            truncatedByDepth: truncatedByDepth,
            stoppedByByteBudget: stoppedByByteBudget
        )
    }

    public static func renderCSV(
        _ data: CSVPreviewData,
        config: EffectivePreviewConfig
    ) -> String {
        var body = String()
        body.reserveCapacity(max(2048, data.bytesRead * 2))

        if data.isEmpty {
            if let src = data.sourceDescription {
                body.append("<div class=\"empty\"><div>Empty file</div><div class=\"sub\">\(HTMLUtil.escape(src))</div></div>")
            } else {
                body.append("<div class=\"empty\">Empty file</div>")
            }
        } else {
            let colCount = max(data.displayedColumnCount, 1)
            body.append("<main class=\"csv-page\"><table class=\"csv-table\">")

            if let headers = data.headers {
                body.append("<thead><tr>")
                for col in 0..<colCount {
                    let cell = col < headers.count ? headers[col] : CSVCell(displayText: "")
                    body.append("<th>")
                    body.append(renderCSVCell(cell))
                    body.append("</th>")
                }
                body.append("</tr></thead>")
            }

            body.append("<tbody>")
            for row in data.rows {
                body.append("<tr>")
                for col in 0..<colCount {
                    let cell = col < row.count ? row[col] : CSVCell(displayText: "")
                    body.append("<td>")
                    body.append(renderCSVCell(cell))
                    body.append("</td>")
                }
                body.append("</tr>")
            }
            body.append("</tbody></table>")

            var notes: [String] = []
            if let src = data.sourceDescription {
                notes.append(src)
            }
            if data.hasMoreData {
                let count = data.rows.count
                let unit = count == 1 ? "row" : "rows"
                let sizeInfo = "\(HTMLUtil.formatByteSize(data.totalFileSize)) \(data.totalSizeLabelPrefix)"
                if data.stoppedBySizeLimit {
                    notes.append("Showing first \(count) \(unit) (\(config.maxSizeKB) KB limit · \(sizeInfo))")
                } else if data.stoppedByLineLimit {
                    notes.append("Showing first \(count) \(unit) (\(config.maxLines)-line limit · \(sizeInfo))")
                } else {
                    notes.append("Previewing head only (\(sizeInfo))")
                }
            }
            if data.totalDetectedColumns > data.displayedColumnCount {
                notes.append("Showing \(data.displayedColumnCount) of \(data.totalDetectedColumns) columns")
            }
            if data.encodingName != "UTF-8" {
                notes.append(data.encodingName)
            }
            if !notes.isEmpty {
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(notes.joined(separator: " · ")))</footer>")
            }
            body.append("</main>")
        }

        return wrapCSVHTML(title: data.fileName, fontSize: config.fontSize, body: body)
    }

    private static func renderCSVCell(_ cell: CSVCell) -> String {
        if cell.isTruncated, let full = cell.fullText {
            return "<details class=\"cell-expand\"><summary>\(HTMLUtil.escape(cell.displayText))<span class=\"ellipsis\">…</span></summary><div class=\"cell-full\">\(HTMLUtil.escape(full))</div></details>"
        }
        return HTMLUtil.escape(cell.displayText)
    }

    public static func renderError(fileName: String, message: String) -> String {
        let body = """
        <div class="empty">
            <div>Unable to preview \(HTMLUtil.escape(fileName))</div>
            <div class="sub">\(HTMLUtil.escape(message))</div>
        </div>
        """
        return wrapHTML(title: fileName, fontSize: SpaceViewerConstants.defaultFontSize, body: body)
    }

    private static let contentSecurityPolicy =
        "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none';"

    private static let contentSecurityPolicyMetaTag =
        "<meta http-equiv=\"Content-Security-Policy\" content=\"\(contentSecurityPolicy)\">"

    private static func documentHead(title: String) -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        \(contentSecurityPolicyMetaTag)
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(HTMLUtil.escape(title))</title>
        """
    }

    private static let baseColorTokensCSS = """
    :root {
        color-scheme: light dark;
        --bg: #ffffff;
        --fg: #111111;
        --fg-secondary: #3a3a3c;
        --muted: #6e6e73;
        --hairline: rgba(0, 0, 0, 0.09);
    }
    @media (prefers-color-scheme: dark) {
        :root {
            --bg: #1e1e1e;
            --fg: #f5f5f7;
            --fg-secondary: #d2d2d7;
            --muted: #98989d;
            --hairline: rgba(255, 255, 255, 0.12);
        }
    }
    """

    private static func wrapHTML(title: String, fontSize: Int, body: String) -> String {
        let codeFontSize = max(11, fontSize - 1)
        return """
        \(documentHead(title: title))
        <style>
        \(baseColorTokensCSS)
        * { box-sizing: border-box; }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            -webkit-font-smoothing: antialiased;
        }
        .content {
            padding: 12px 16px 18px;
        }
        .code {
            margin: 0;
            font-family: "SF Mono", ui-monospace, Menlo, Monaco, "PingFang SC", monospace;
            font-size: \(codeFontSize)px;
            line-height: 1.48;
            color: var(--fg);
            white-space: pre-wrap;
            word-break: break-word;
            tab-size: 4;
        }
        .fallback {
            margin: 10px 0;
            padding: 6px 0 6px 10px;
            border-left: 2px solid var(--hairline);
        }
        .note {
            margin-bottom: 4px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 11px;
            color: var(--muted);
        }
        .footnote {
            margin-top: 14px;
            padding-top: 10px;
            border-top: 1px solid var(--hairline);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 11.5px;
            color: var(--muted);
        }
        .empty {
            padding: 40px 24px;
            text-align: center;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 12.5px;
            color: var(--muted);
        }
        .empty .sub {
            margin-top: 6px;
            font-size: 11.5px;
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private static func wrapMarkdownHTML(title: String, body: String) -> String {
        """
        \(documentHead(title: title))
        <style>
        \(baseColorTokensCSS)
        :root {
            --hairline-strong: rgba(0, 0, 0, 0.16);
            --surface: rgba(0, 0, 0, 0.025);
            --surface-strong: rgba(0, 0, 0, 0.052);
            --code-bg: rgba(0, 0, 0, 0.03);
            --link-underline: rgba(17, 17, 17, 0.28);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --hairline-strong: rgba(255, 255, 255, 0.22);
                --surface: rgba(255, 255, 255, 0.04);
                --surface-strong: rgba(255, 255, 255, 0.08);
                --code-bg: rgba(255, 255, 255, 0.05);
                --link-underline: rgba(245, 245, 247, 0.34);
            }
        }
        * { box-sizing: border-box; }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", sans-serif;
            font-size: 13.5px;
            line-height: 1.6;
            -webkit-font-smoothing: antialiased;
            text-rendering: optimizeLegibility;
        }
        .markdown {
            max-width: 860px;
            margin: 0 auto;
            padding: 18px 24px 24px;
            word-wrap: break-word;
            overflow-wrap: break-word;
        }
        .markdown > :first-child { margin-top: 0; }
        .markdown > :last-child { margin-bottom: 0; }

        /* Headings */
        .markdown h1, .markdown h2, .markdown h3, .markdown h4, .markdown h5, .markdown h6 {
            font-family: "SF Pro Display", -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-weight: 600;
            line-height: 1.3;
            color: var(--fg);
            margin: 1.35em 0 0.5em;
        }
        .markdown h1 {
            font-size: 1.56em;
            letter-spacing: -0.02em;
            padding-bottom: 0.28em;
            border-bottom: 1px solid var(--hairline);
            margin-top: 0.1em;
        }
        .markdown h2 {
            font-size: 1.28em;
            letter-spacing: -0.014em;
            padding-bottom: 0.2em;
            border-bottom: 1px solid var(--hairline);
        }
        .markdown h3 { font-size: 1.12em; letter-spacing: -0.008em; }
        .markdown h4 { font-size: 1.0em; }
        .markdown h5 { font-size: 0.94em; color: var(--fg-secondary); }
        .markdown h6 { font-size: 0.88em; color: var(--muted); }

        /* Prose & Inline */
        .markdown p { margin: 0 0 0.8em; }
        .markdown a {
            color: var(--fg);
            text-decoration: underline;
            text-decoration-color: var(--link-underline);
            text-underline-offset: 2px;
            text-decoration-thickness: 1px;
        }
        .markdown a:hover {
            text-decoration-color: var(--fg);
        }
        .markdown strong { font-weight: 600; color: var(--fg); }
        .markdown del { color: var(--muted); }
        .markdown mark {
            background: var(--surface-strong);
            color: var(--fg);
            padding: 0.05em 0.25em;
            border-radius: 3px;
        }
        .markdown code {
            font-family: "SF Mono", ui-monospace, Menlo, Monaco, "PingFang SC", monospace;
            font-size: 0.86em;
            background: var(--surface-strong);
            padding: 0.12em 0.34em;
            border-radius: 4px;
            word-break: break-word;
        }
        .markdown kbd {
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 0.8em;
            padding: 1px 5px;
            border-radius: 4px;
            background: var(--surface);
            border: 1px solid var(--hairline-strong);
            border-bottom-width: 2px;
            color: var(--fg-secondary);
        }
        .markdown hr {
            border: 0;
            border-top: 1px solid var(--hairline);
            margin: 18px 0;
        }

        /* Lists & Task Lists */
        .markdown ul, .markdown ol {
            margin: 0 0 0.85em;
            padding-left: 1.55em;
        }
        .markdown ul ul, .markdown ul ol, .markdown ol ul, .markdown ol ol {
            margin-top: 0.25em;
            margin-bottom: 0.25em;
        }
        .markdown li { margin: 0.2em 0; }
        .markdown li > p { margin: 0.25em 0; }
        .markdown li > p:first-child { margin-top: 0; }
        .markdown li > p:last-child { margin-bottom: 0; }
        .markdown ul.task-list {
            list-style: none;
            padding-left: 0.2em;
        }
        .markdown ul.task-list ul.task-list {
            padding-left: 1.4em;
        }
        .markdown li.task-item {
            list-style: none;
        }
        .markdown .task-line {
            display: flex;
            align-items: flex-start;
            gap: 7px;
        }
        .markdown .task-box {
            flex: 0 0 14px;
            margin-top: 4px;
            color: var(--muted);
        }
        .markdown .task-box.is-checked {
            color: var(--fg-secondary);
        }
        .markdown .task-text {
            flex: 1;
            min-width: 0;
        }
        .markdown li.task-item.is-checked > .task-line > .task-text {
            color: var(--muted);
        }

        /* Blockquotes & Monochrome Callouts */
        .markdown blockquote {
            margin: 12px 0;
            padding: 1px 0 1px 13px;
            border-left: 2px solid var(--hairline-strong);
            color: var(--fg-secondary);
        }
        .markdown blockquote > :first-child { margin-top: 0; }
        .markdown blockquote > :last-child { margin-bottom: 0; }
        .markdown .callout {
            position: relative;
            margin: 12px 0;
            padding: 10px 13px 10px 16px;
            border-radius: 7px;
            background: var(--surface);
            border: 1px solid var(--hairline);
            overflow: hidden;
        }
        .markdown .callout::before {
            content: "";
            position: absolute;
            left: 0;
            top: 0;
            bottom: 0;
            width: 2.5px;
            background: var(--hairline-strong);
        }
        .markdown .callout-warning::before, .markdown .callout-caution::before {
            background: var(--fg-secondary);
        }
        .markdown .callout-title {
            display: flex;
            align-items: center;
            gap: 6px;
            font-size: 12px;
            font-weight: 600;
            color: var(--fg);
            margin-bottom: 4px;
            line-height: 1.35;
        }
        .markdown .callout-icon {
            color: var(--fg-secondary);
            flex-shrink: 0;
        }
        .markdown .callout > p:last-child, .markdown .callout > :last-child {
            margin-bottom: 0;
        }

        /* Code Blocks */
        .markdown .code-block {
            margin: 12px 0;
            border-radius: 6px;
            background: var(--code-bg);
            border: 1px solid var(--hairline);
            overflow: hidden;
        }
        .markdown .code-lang {
            padding: 6px 12px 0;
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 10.5px;
            letter-spacing: 0.02em;
            color: var(--muted);
            user-select: none;
        }
        .markdown .code-block pre {
            margin: 0;
            padding: 10px 12px;
            overflow-x: auto;
            -webkit-overflow-scrolling: touch;
        }
        .markdown .code-lang + pre {
            padding-top: 6px;
        }
        .markdown .code-block pre code {
            display: block;
            padding: 0;
            background: transparent;
            border-radius: 0;
            font-size: 12px;
            line-height: 1.48;
            white-space: pre;
            word-break: normal;
            tab-size: 4;
            color: var(--fg);
        }
        .markdown .raw-html, .markdown .code-fallback {
            margin: 12px 0;
            padding: 10px 12px;
            border-radius: 6px;
            background: var(--code-bg);
            border: 1px solid var(--hairline);
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 12px;
            line-height: 1.48;
            white-space: pre-wrap;
            word-break: break-word;
            color: var(--fg-secondary);
        }

        /* GFM Tables */
        .markdown .table-wrap {
            margin: 12px 0;
            overflow-x: auto;
            border: 1px solid var(--hairline);
            border-radius: 6px;
        }
        .markdown table {
            width: 100%;
            border-collapse: collapse;
            font-size: 12.5px;
            line-height: 1.45;
        }
        .markdown thead th {
            text-align: left;
            font-weight: 500;
            color: var(--fg);
            background: var(--surface);
            padding: 6px 10px;
            border-bottom: 1px solid var(--hairline-strong);
        }
        .markdown tbody td {
            padding: 5.5px 10px;
            border-bottom: 1px solid var(--hairline);
            vertical-align: top;
        }
        .markdown tbody tr:last-child td {
            border-bottom: 0;
        }

        /* YAML Frontmatter */
        .markdown .frontmatter {
            margin: 0 0 16px;
            padding: 10px 13px;
            border-radius: 7px;
            background: var(--surface);
            border: 1px solid var(--hairline);
        }
        .markdown .fm-grid {
            margin: 0;
            display: grid;
            grid-template-columns: minmax(68px, auto) 1fr;
            gap: 5px 14px;
            align-items: baseline;
            font-size: 12px;
            line-height: 1.45;
        }
        .markdown .fm-key {
            color: var(--muted);
            font-weight: 500;
            white-space: nowrap;
        }
        .markdown .fm-val {
            margin: 0;
            color: var(--fg-secondary);
            min-width: 0;
        }
        .markdown .fm-tags {
            display: inline-flex;
            flex-wrap: wrap;
            gap: 5px;
        }
        .markdown .fm-tag {
            display: inline-block;
            padding: 1px 6px;
            border-radius: 4px;
            background: var(--surface-strong);
            font-size: 11px;
            color: var(--fg-secondary);
        }

        /* Images & Elegant Sandboxed Placeholders */
        .markdown .img-figure {
            margin: 14px 0;
            text-align: center;
        }
        .markdown .img-figure img {
            max-width: 100%;
            height: auto;
            border-radius: 7px;
            border: 1px solid var(--hairline);
        }
        .markdown .img-figure figcaption {
            margin-top: 6px;
            font-size: 11.5px;
            color: var(--muted);
        }
        .markdown .img-inline {
            max-height: 1.35em;
            vertical-align: -0.18em;
            border-radius: 3px;
        }
        .markdown .img-card {
            margin: 12px 0;
            padding: 10px 13px;
            display: flex;
            align-items: center;
            gap: 12px;
            border-radius: 8px;
            background: var(--surface);
            border: 1px solid var(--hairline);
        }
        .markdown .img-card-icon {
            width: 34px;
            height: 34px;
            flex: 0 0 34px;
            border-radius: 7px;
            background: var(--surface-strong);
            color: var(--muted);
            display: flex;
            align-items: center;
            justify-content: center;
        }
        .markdown .img-card-body {
            flex: 1;
            min-width: 0;
        }
        .markdown .img-card-title {
            font-size: 12.5px;
            font-weight: 500;
            color: var(--fg);
            line-height: 1.35;
            overflow-wrap: anywhere;
        }
        .markdown .img-card-meta {
            margin-top: 2px;
            display: flex;
            align-items: center;
            flex-wrap: wrap;
            gap: 6px;
            font-size: 11px;
            color: var(--muted);
            line-height: 1.38;
        }
        .markdown .img-card-path {
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 10.5px;
            max-width: 100%;
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
        }
        .markdown .img-card-sep {
            opacity: 0.65;
        }
        .markdown .img-card-kind {
            flex-shrink: 0;
        }
        .markdown .img-chip {
            display: inline-flex;
            align-items: center;
            gap: 4px;
            vertical-align: -0.16em;
            padding: 1px 6px 1px 5px;
            border-radius: 4px;
            background: var(--surface);
            border: 1px solid var(--hairline);
            font-size: 0.84em;
            line-height: 1.4;
            color: var(--fg-secondary);
            max-width: 100%;
        }
        .markdown .img-chip-icon {
            color: var(--muted);
            flex-shrink: 0;
        }
        .markdown .img-chip-label {
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
        }

        /* Notes, Footnotes & Empty State */
        .note {
            margin-bottom: 10px;
            font-size: 11.5px;
            color: var(--muted);
        }
        .footnote {
            margin-top: 18px;
            padding-top: 10px;
            border-top: 1px solid var(--hairline);
            font-size: 11.5px;
            color: var(--muted);
        }
        .empty {
            padding: 40px 24px;
            text-align: center;
            font-size: 12.5px;
            color: var(--muted);
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private static func wrapArchiveHTML(title: String, body: String) -> String {
        """
        \(documentHead(title: title))
        <style>
        \(baseColorTokensCSS)
        :root {
            --surface: rgba(0, 0, 0, 0.032);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --surface: rgba(255, 255, 255, 0.05);
            }
        }
        * { box-sizing: border-box; }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", sans-serif;
            font-size: 12px;
            line-height: 1.38;
            -webkit-font-smoothing: antialiased;
        }
        .svg-sprite {
            position: absolute;
            width: 0;
            height: 0;
            overflow: hidden;
        }
        .archive {
            padding: 10px 14px 16px;
        }
        .tree {
            display: block;
            list-style: none;
            margin: 0;
            padding: 0;
        }
        .tree-item {
            margin: 0;
            padding: 0;
        }
        .folder {
            margin: 0;
            padding: 0;
        }
        .folder > summary {
            list-style: none;
            cursor: pointer;
            user-select: none;
            min-height: 26px;
        }
        .folder > summary::-webkit-details-marker {
            display: none;
        }
        .folder > summary:focus-visible {
            outline: 2px solid var(--fg);
            outline-offset: -2px;
        }
        .row {
            display: flex;
            align-items: center;
            gap: 6px;
            min-height: 26px;
            padding: 2.5px 6px;
            border-radius: 5px;
            color: var(--fg);
        }
        .row:hover {
            background: var(--surface);
        }
        .caret {
            width: 12px;
            height: 12px;
            flex: 0 0 12px;
            display: inline-flex;
            align-items: center;
            justify-content: center;
            color: var(--muted);
            transition: transform 120ms ease;
        }
        .folder[open] > summary .caret {
            transform: rotate(90deg);
        }
        .caret-spacer {
            width: 12px;
            height: 12px;
            flex: 0 0 12px;
        }
        .icon {
            width: 14px;
            height: 14px;
            flex: 0 0 14px;
        }
        .icon-folder {
            color: var(--fg-secondary);
        }
        .icon-file {
            color: var(--muted);
        }
        .name {
            flex: 1 1 auto;
            min-width: 0;
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
        }
        .row-folder > .name,
        .row-folder-empty > .name {
            font-weight: 500;
        }
        .symlink-target {
            color: var(--muted);
            font-weight: 400;
        }
        .size {
            flex: 0 0 auto;
            margin-left: 20px;
            font-size: 11px;
            font-variant-numeric: tabular-nums;
            color: var(--muted);
            white-space: nowrap;
        }
        .children {
            list-style: none;
            margin: 0 0 0 11px;
            padding: 0 0 0 10px;
            border-left: 1px solid var(--hairline);
        }
        .row.is-encrypted,
        .row.is-encrypted .icon,
        .row.is-encrypted .name,
        .row.is-encrypted .size,
        .row.is-encrypted .symlink-target {
            color: var(--muted);
        }
        .footnote {
            margin-top: 12px;
            padding-top: 9px;
            border-top: 1px solid var(--hairline);
            font-size: 11.5px;
            color: var(--muted);
        }
        .empty {
            padding: 40px 24px;
            text-align: center;
            font-size: 12.5px;
            color: var(--muted);
        }
        .empty .sub {
            margin-top: 6px;
            font-size: 11.5px;
        }
        </style>
        </head>
        <body>
        <svg class="svg-sprite" aria-hidden="true"><defs><symbol id="sv-icon-chevron" viewBox="0 0 8 8" fill="none"><path d="M2.5 1.5L5.5 4L2.5 6.5" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></symbol><symbol id="sv-icon-folder" viewBox="0 0 16 16" fill="none"><path d="M1.75 4.25C1.75 3.42 2.42 2.75 3.25 2.75H6.15C6.53 2.75 6.89 2.9 7.16 3.17L8.09 4.1C8.23 4.24 8.42 4.32 8.62 4.32H12.75C13.58 4.32 14.25 4.99 14.25 5.82V11.75C14.25 12.58 13.58 13.25 12.75 13.25H3.25C2.42 13.25 1.75 12.58 1.75 11.75V4.25Z" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/></symbol><symbol id="sv-icon-file" viewBox="0 0 16 16" fill="none"><path d="M3.75 2.75C3.75 2.2 4.2 1.75 4.75 1.75H9.1C9.37 1.75 9.62 1.86 9.81 2.04L12.46 4.69C12.64 4.88 12.75 5.13 12.75 5.4V13.25C12.75 13.8 12.3 14.25 11.75 14.25H4.75C4.2 14.25 3.75 13.8 3.75 13.25V2.75Z" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/><path d="M9.25 1.9V4.75C9.25 5.03 9.47 5.25 9.75 5.25H12.6" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/></symbol></defs></svg>
        \(body)
        </body>
        </html>
        """
    }

    private static func wrapCSVHTML(title: String, fontSize: Int, body: String) -> String {
        let tableFontSize = max(10, fontSize - 2)
        return """
        \(documentHead(title: title))
        <style>
        \(baseColorTokensCSS)
        :root {
            --grid: #e2e2e2;
            --surface: rgba(0, 0, 0, 0.03);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --grid: rgba(255, 255, 255, 0.14);
                --surface: rgba(255, 255, 255, 0.05);
            }
        }
        * { box-sizing: border-box; }
        html {
            scroll-padding-top: 44px;
        }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", "PingFang SC", "Hiragino Sans GB", sans-serif;
            font-size: \(tableFontSize)px;
            line-height: 1.28;
            -webkit-font-smoothing: antialiased;
        }
        .csv-page {
            display: inline-block;
            min-width: 100%;
            padding: 8px 10px 14px;
        }
        .csv-table {
            width: auto;
            border-collapse: separate;
            border-spacing: 0;
            border-left: 1px solid var(--grid);
            font-size: \(tableFontSize)px;
            line-height: 1.28;
            background: var(--bg);
        }
        .csv-table th, .csv-table td {
            padding: 3px 6px;
            text-align: left;
            vertical-align: middle;
            border-right: 1px solid var(--grid);
            border-bottom: 1px solid var(--grid);
            white-space: nowrap;
            color: var(--fg);
        }
        .csv-table thead th {
            position: sticky;
            top: 0;
            z-index: 10;
            padding: 5px 6px;
            background: var(--bg);
            font-weight: 400;
            box-shadow: inset 0 1px 0 var(--grid);
        }
        .csv-table > tbody:first-child > tr:first-child > td {
            border-top: 1px solid var(--grid);
        }
        .cell-expand {
            white-space: normal;
        }
        .cell-expand summary {
            display: inline-flex;
            align-items: center;
            min-height: 24px;
            min-width: 24px;
            margin: -3px 0;
            vertical-align: middle;
            cursor: pointer;
            list-style: none;
            white-space: nowrap;
            border-radius: 3px;
        }
        .cell-expand summary::-webkit-details-marker {
            display: none;
        }
        .cell-expand summary:focus-visible {
            outline: 2px solid var(--fg);
            outline-offset: 1px;
        }
        .cell-expand .ellipsis {
            color: var(--muted);
            margin-left: 2px;
        }
        .cell-expand[open] summary {
            color: var(--muted);
            font-size: 11px;
            margin-bottom: 4px;
        }
        .cell-full {
            white-space: pre-wrap;
            word-break: break-word;
            max-width: 480px;
            padding: 6px 8px;
            border-radius: 5px;
            background: var(--surface);
            border: 1px solid var(--grid);
            color: var(--fg-secondary);
            font-size: \(max(11, tableFontSize))px;
        }
        .footnote {
            margin-top: 10px;
            font-size: 11.5px;
            color: var(--muted);
        }
        .empty {
            padding: 56px 24px;
            text-align: center;
            font-size: 13px;
            color: var(--muted);
        }
        .empty .sub {
            margin-top: 6px;
            font-size: 12px;
        }
        </style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }
}
