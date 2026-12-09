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
            body.append("<div class=\"empty\">空文件</div>")
        } else {
            body.append("<main class=\"content\">")
            var hasOpenPre = false

            for record in data.records {
                if record.isValidJSON && !record.truncatedByLineLimit && !record.truncatedBySizeLimit {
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
                        note = "第 \(record.lineNumber) 行 · 达到读取大小上限已截断"
                    } else if record.truncatedByLineLimit {
                        note = "第 \(record.lineNumber) 行 · 单行过长已截断"
                    } else {
                        note = "第 \(record.lineNumber) 行 · 非标准 JSON（原文展示）"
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

            if data.hasMoreData {
                let reason: String
                if data.stoppedBySizeLimit {
                    reason = "已预览前 \(data.records.count) 条（达到 \(config.maxSizeKB) KB 上限 · 文件共 \(HTMLUtil.formatByteSize(data.totalFileSize))）"
                } else if data.stoppedByLineLimit {
                    reason = "已预览前 \(data.records.count) 条（达到 \(config.maxLines) 行上限 · 文件共 \(HTMLUtil.formatByteSize(data.totalFileSize))）"
                } else {
                    reason = "仅预览文件头部（共 \(HTMLUtil.formatByteSize(data.totalFileSize))）"
                }
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(reason))</footer>")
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
            body.append("<div class=\"empty\">空文件</div>")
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
                body.append("<div class=\"note fallback-banner\">Markdown 解析异常 · 原文展示</div>\n")
            }

            body.append(data.bodyHTML)

            if data.hasMoreData {
                let reason: String
                if data.stoppedBySizeLimit {
                    reason = "已预览文件前 \(config.maxSizeKB) KB（达到读取大小上限 · 文件共 \(HTMLUtil.formatByteSize(data.totalFileSize))）"
                } else {
                    reason = "仅预览文件头部（共 \(HTMLUtil.formatByteSize(data.totalFileSize))）"
                }
                body.append("<footer class=\"footnote\">\(HTMLUtil.escape(reason))</footer>")
            }

            body.append("</article>")
        }

        return wrapMarkdownHTML(title: data.fileName, body: body)
    }

    public static func renderError(fileName: String, message: String) -> String {
        let body = """
        <div class="empty">
            <div>无法预览 \(HTMLUtil.escape(fileName))</div>
            <div class="sub">\(HTMLUtil.escape(message))</div>
        </div>
        """
        return wrapHTML(title: fileName, fontSize: SpaceViewerConstants.defaultFontSize, body: body)
    }

    private static func wrapHTML(title: String, fontSize: Int, body: String) -> String {
        """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(HTMLUtil.escape(title))</title>
        <style>
        :root {
            color-scheme: light dark;
            --bg: #ffffff;
            --fg: #1d1d1f;
            --muted: #86868b;
            --hairline: rgba(0, 0, 0, 0.08);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --bg: #1e1e1e;
                --fg: #f5f5f7;
                --muted: #8e8e93;
                --hairline: rgba(255, 255, 255, 0.12);
            }
        }
        * { box-sizing: border-box; }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            -webkit-font-smoothing: antialiased;
        }
        .content {
            padding: 18px 22px 24px;
        }
        .code {
            margin: 0;
            font-family: "SF Mono", ui-monospace, Menlo, Monaco, "PingFang SC", monospace;
            font-size: \(fontSize)px;
            line-height: 1.55;
            color: var(--fg);
            white-space: pre-wrap;
            word-break: break-word;
            tab-size: 4;
        }
        .fallback {
            margin: 12px 0;
            padding: 8px 0 8px 12px;
            border-left: 2px solid var(--hairline);
        }
        .note {
            margin-bottom: 4px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 11px;
            color: var(--muted);
        }
        .footnote {
            margin-top: 18px;
            padding-top: 12px;
            border-top: 1px solid var(--hairline);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 12px;
            color: var(--muted);
        }
        .empty {
            padding: 56px 24px;
            text-align: center;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: 13px;
            color: var(--muted);
        }
        .empty .sub {
            margin-top: 6px;
            font-size: 12px;
            opacity: 0.8;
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
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(HTMLUtil.escape(title))</title>
        <style>
        :root {
            color-scheme: light dark;
            --bg: #ffffff;
            --fg: #1d1d1f;
            --fg-secondary: #424245;
            --muted: #86868b;
            --hairline: rgba(0, 0, 0, 0.08);
            --hairline-strong: rgba(0, 0, 0, 0.16);
            --surface: rgba(0, 0, 0, 0.026);
            --surface-strong: rgba(0, 0, 0, 0.055);
            --code-bg: rgba(0, 0, 0, 0.032);
            --link-underline: rgba(29, 29, 31, 0.30);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --bg: #1e1e1e;
                --fg: #f5f5f7;
                --fg-secondary: #d2d2d7;
                --muted: #8e8e93;
                --hairline: rgba(255, 255, 255, 0.11);
                --hairline-strong: rgba(255, 255, 255, 0.22);
                --surface: rgba(255, 255, 255, 0.042);
                --surface-strong: rgba(255, 255, 255, 0.085);
                --code-bg: rgba(255, 255, 255, 0.055);
                --link-underline: rgba(245, 245, 247, 0.36);
            }
        }
        * { box-sizing: border-box; }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Hiragino Sans GB", sans-serif;
            font-size: 14.5px;
            line-height: 1.7;
            -webkit-font-smoothing: antialiased;
            text-rendering: optimizeLegibility;
        }
        .markdown {
            max-width: 760px;
            margin: 0 auto;
            padding: clamp(18px, 4vw, 32px) clamp(18px, 5vw, 38px) clamp(28px, 5vw, 44px);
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
            margin: 1.55em 0 0.6em;
        }
        .markdown h1 {
            font-size: 1.72em;
            letter-spacing: -0.022em;
            padding-bottom: 0.34em;
            border-bottom: 1px solid var(--hairline);
            margin-top: 0.2em;
        }
        .markdown h2 {
            font-size: 1.34em;
            letter-spacing: -0.015em;
            padding-bottom: 0.24em;
            border-bottom: 1px solid var(--hairline);
        }
        .markdown h3 { font-size: 1.14em; letter-spacing: -0.01em; }
        .markdown h4 { font-size: 1.02em; }
        .markdown h5 { font-size: 0.94em; color: var(--fg-secondary); }
        .markdown h6 { font-size: 0.88em; color: var(--muted); }

        /* Prose & Inline */
        .markdown p { margin: 0 0 0.95em; }
        .markdown a {
            color: var(--fg);
            text-decoration: underline;
            text-decoration-color: var(--link-underline);
            text-underline-offset: 2.5px;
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
            padding: 0.14em 0.38em;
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
            margin: 24px 0;
        }

        /* Lists & Task Lists */
        .markdown ul, .markdown ol {
            margin: 0 0 1em;
            padding-left: 1.65em;
        }
        .markdown ul ul, .markdown ul ol, .markdown ol ul, .markdown ol ol {
            margin-top: 0.3em;
            margin-bottom: 0.3em;
        }
        .markdown li { margin: 0.26em 0; }
        .markdown li > p { margin: 0.3em 0; }
        .markdown li > p:first-child { margin-top: 0; }
        .markdown li > p:last-child { margin-bottom: 0; }
        .markdown ul.task-list {
            list-style: none;
            padding-left: 0.2em;
        }
        .markdown ul.task-list ul.task-list {
            padding-left: 1.45em;
        }
        .markdown li.task-item {
            list-style: none;
        }
        .markdown .task-line {
            display: flex;
            align-items: flex-start;
            gap: 8px;
        }
        .markdown .task-box {
            flex: 0 0 14px;
            margin-top: 5px;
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
            margin: 14px 0;
            padding: 2px 0 2px 15px;
            border-left: 2.5px solid var(--hairline-strong);
            color: var(--fg-secondary);
        }
        .markdown blockquote > :first-child { margin-top: 0; }
        .markdown blockquote > :last-child { margin-bottom: 0; }
        .markdown .callout {
            position: relative;
            margin: 16px 0;
            padding: 12px 15px 12px 18px;
            border-radius: 8px;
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
            width: 3px;
            background: var(--hairline-strong);
        }
        .markdown .callout-warning::before, .markdown .callout-caution::before {
            background: var(--fg-secondary);
        }
        .markdown .callout-title {
            display: flex;
            align-items: center;
            gap: 6px;
            font-size: 12.5px;
            font-weight: 600;
            color: var(--fg);
            margin-bottom: 5px;
            line-height: 1.4;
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
            margin: 16px 0;
            border-radius: 8px;
            background: var(--code-bg);
            border: 1px solid var(--hairline);
            overflow: hidden;
        }
        .markdown .code-lang {
            padding: 7px 14px 0;
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 10.5px;
            letter-spacing: 0.02em;
            color: var(--muted);
            user-select: none;
        }
        .markdown .code-block pre {
            margin: 0;
            padding: 12px 14px;
            overflow-x: auto;
            -webkit-overflow-scrolling: touch;
        }
        .markdown .code-lang + pre {
            padding-top: 7px;
        }
        .markdown .code-block pre code {
            display: block;
            padding: 0;
            background: transparent;
            border-radius: 0;
            font-size: 12.5px;
            line-height: 1.58;
            white-space: pre;
            word-break: normal;
            tab-size: 4;
            color: var(--fg);
        }
        .markdown .raw-html, .markdown .code-fallback {
            margin: 14px 0;
            padding: 12px 14px;
            border-radius: 8px;
            background: var(--code-bg);
            border: 1px solid var(--hairline);
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 12.5px;
            line-height: 1.55;
            white-space: pre-wrap;
            word-break: break-word;
            color: var(--fg-secondary);
        }

        /* GFM Tables */
        .markdown .table-wrap {
            margin: 16px 0;
            overflow-x: auto;
            border: 1px solid var(--hairline);
            border-radius: 8px;
        }
        .markdown table {
            width: 100%;
            border-collapse: collapse;
            font-size: 13.5px;
            line-height: 1.55;
        }
        .markdown thead th {
            text-align: left;
            font-weight: 600;
            color: var(--fg);
            background: var(--surface);
            padding: 9px 13px;
            border-bottom: 1px solid var(--hairline-strong);
        }
        .markdown tbody td {
            padding: 8px 13px;
            border-bottom: 1px solid var(--hairline);
            vertical-align: top;
        }
        .markdown tbody tr:last-child td {
            border-bottom: 0;
        }

        /* YAML Frontmatter */
        .markdown .frontmatter {
            margin: 0 0 22px;
            padding: 12px 15px;
            border-radius: 9px;
            background: var(--surface);
            border: 1px solid var(--hairline);
        }
        .markdown .fm-grid {
            margin: 0;
            display: grid;
            grid-template-columns: minmax(72px, auto) 1fr;
            gap: 6px 16px;
            align-items: baseline;
            font-size: 12.5px;
            line-height: 1.5;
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
            padding: 1px 7px;
            border-radius: 4px;
            background: var(--surface-strong);
            font-size: 11.5px;
            color: var(--fg-secondary);
        }

        /* Images & Elegant Sandboxed Placeholders */
        .markdown .img-figure {
            margin: 18px 0;
            text-align: center;
        }
        .markdown .img-figure img {
            max-width: 100%;
            height: auto;
            border-radius: 8px;
            border: 1px solid var(--hairline);
        }
        .markdown .img-figure figcaption {
            margin-top: 7px;
            font-size: 12px;
            color: var(--muted);
        }
        .markdown .img-inline {
            max-height: 1.4em;
            vertical-align: -0.2em;
            border-radius: 3px;
        }
        .markdown .img-card {
            margin: 16px 0;
            padding: 13px 16px;
            display: flex;
            align-items: center;
            gap: 14px;
            border-radius: 10px;
            background: var(--surface);
            border: 1px solid var(--hairline);
        }
        .markdown .img-card-icon {
            width: 38px;
            height: 38px;
            flex: 0 0 38px;
            border-radius: 8px;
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
            font-size: 13px;
            font-weight: 500;
            color: var(--fg);
            line-height: 1.38;
            overflow-wrap: anywhere;
        }
        .markdown .img-card-meta {
            margin-top: 2px;
            display: flex;
            align-items: center;
            flex-wrap: wrap;
            gap: 6px;
            font-size: 11.5px;
            color: var(--muted);
            line-height: 1.4;
        }
        .markdown .img-card-path {
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 11px;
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
            padding: 1px 7px 1px 5px;
            border-radius: 5px;
            background: var(--surface);
            border: 1px solid var(--hairline);
            font-size: 0.84em;
            line-height: 1.45;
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
            margin-top: 24px;
            padding-top: 12px;
            border-top: 1px solid var(--hairline);
            font-size: 12px;
            color: var(--muted);
        }
        .empty {
            padding: 56px 24px;
            text-align: center;
            font-size: 13px;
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
}
