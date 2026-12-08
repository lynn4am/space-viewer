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
}
