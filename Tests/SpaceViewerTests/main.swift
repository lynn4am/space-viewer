import CoreFoundation
import Foundation
import SpaceViewerCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func assertTrue(_ condition: Bool, _ message: String, line: Int = #line) throws {
    if !condition {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", line: Int = #line) throws {
    if actual != expected {
        throw TestFailure(description: "Line \(line): expected \(expected), got \(actual). \(message)")
    }
}

func unwrap<T>(_ value: T?, _ message: String, line: Int = #line) throws -> T {
    guard let value else {
        throw TestFailure(description: "Line \(line): unexpected nil: \(message)")
    }
    return value
}

func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("SpaceViewerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func testConfigPartialAndFlexibleMaxSizeDecoding() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let json = """
    {
      "max_lines": 42,
      "max_size": "256KB",
      "legacy_unused_key": true
    }
    """
    let url = tempDir.appendingPathComponent("config.json")
    try Data(json.utf8).write(to: url)

    let cfg = ConfigStore.load(from: url)
    try assertEqual(cfg.maxLines, 42)
    try assertEqual(cfg.maxSizeKB, 256)

    let eff = cfg.effective()
    try assertEqual(eff.maxLines, 42)
    try assertEqual(eff.maxSizeKB, 256)
    try assertEqual(eff.maxSizeBytes, 256 * 1024)
    try assertEqual(eff.indent, 4)
}

func testConfigRoundTripSaveLoad() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let cfg = SpaceViewerConfig(maxLines: 75, maxSizeKB: 384)
    let url = tempDir.appendingPathComponent("nested/config.json")
    try ConfigStore.save(cfg, to: url)
    let reloaded = ConfigStore.load(from: url)
    try assertEqual(reloaded, cfg)
}

func testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes() throws {
    let rawLine = #"{"isbn":"9787547714416","uri":"tos:\/\/dev-bucket\/\u5f90\u6d0b\/a.pdf","big_id":9007199254740993123,"emoji":"\uD83D\uDE00","html":"<b>1 & 2</b>","ok":true,"empty":null}"#
    let formatted = try unwrap(JSONLFormatter.formatSingleJSON(data: Data(rawLine.utf8), indent: 4), "format JSON")

    let isbnIdx = try unwrap(formatted.range(of: "\"isbn\""), "isbn")
    let uriIdx = try unwrap(formatted.range(of: "\"uri\""), "uri")
    let bigIdIdx = try unwrap(formatted.range(of: "\"big_id\""), "big_id")
    try assertTrue(isbnIdx.lowerBound < uriIdx.lowerBound, "isbn should precede uri")
    try assertTrue(uriIdx.lowerBound < bigIdIdx.lowerBound, "uri should precede big_id")

    try assertTrue(formatted.contains("    \"isbn\": \"9787547714416\","), "should use 4-space indentation")
    try assertTrue(formatted.contains("tos://dev-bucket/徐洋/a.pdf"), "should unescape Chinese and slashes")
    try assertTrue(!formatted.contains(#"\/"#), "should not escape forward slash")
    try assertTrue(formatted.contains("9007199254740993123"), "should preserve 64-bit integer verbatim")
    try assertTrue(formatted.contains("😀"), "should decode UTF-16 surrogate pair")
}

func testJSONLMaxLinesAndMonochromeHTMLRendering() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("sample.jsonl")
    var content = ""
    for i in 1...20 {
        if i == 3 {
            content += "{broken json line\n"
        } else {
            content += "{\"index\":\(i),\"title\":\"中文书籍_<b>\(i)</b>\"}\n"
        }
    }
    try Data(content.utf8).write(to: fileURL)

    let effective = SpaceViewerConfig(maxLines: 5, maxSizeKB: 64).effective()
    let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: effective)
    try assertEqual(parsed.records.count, 5)
    try assertTrue(parsed.stoppedByLineLimit, "should stop by max_lines")
    try assertTrue(parsed.hasMoreData, "should mark hasMoreData")
    try assertEqual(parsed.invalidCount, 1)
    try assertTrue(!parsed.records[2].isValidJSON, "line 3 should be malformed")
    try assertTrue(parsed.records[0].isValidJSON, "line 1 should be valid")

    let html = HTMLRenderer.renderJSONL(parsed, config: effective)
    try assertTrue(html.contains("中文书籍_&lt;b&gt;1&lt;/b&gt;"), "should escape HTML while preserving Chinese")
    try assertTrue(!html.contains("<b>1</b>"), "should not emit unescaped HTML tags")
    try assertTrue(!html.contains("summary-bar"), "should not include summary bar")
    try assertTrue(!html.contains("<span class=\"jk\""), "should use clean monochrome text without syntax color spans")
    try assertTrue(html.contains("Invalid JSON"), "should show subtle note for malformed line")
    try assertTrue(html.contains("5-line limit"), "should show subtle truncation footnote")
}

func testJSONLSingleLineByteCapTrimsUTF8Cleanly() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("huge_line.jsonl")
    let longChinese = String(repeating: "汉", count: 500)
    let line = "{\"text\":\"\(longChinese)\"}\n{\"next\":true}\n"
    try Data(line.utf8).write(to: fileURL)

    let effective = EffectivePreviewConfig(
        maxLines: 10,
        maxSizeBytes: 64 * 1024,
        maxSizeKB: 64,
        indent: 4,
        maxLineBytes: 300,
        fontSize: 13
    )
    let parsed = try JSONLFormatter.loadAndFormat(url: fileURL, config: effective)
    try assertEqual(parsed.records.count, 2)
    try assertTrue(parsed.records[0].truncatedByLineLimit, "first line should be truncated")
    try assertTrue(!parsed.records[0].text.contains("\u{FFFD}"), "should not leave broken UTF-8 replacement char")
    try assertTrue(parsed.records[1].isValidJSON, "second line should still parse cleanly")
}

func testMarkdownHeadTextTruncationAndBOM() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let fileURL = tempDir.appendingPathComponent("long.md")
    var bytes = Data([0xEF, 0xBB, 0xBF]) // UTF-8 BOM
    let paragraph = "# 中文标题\n\n这是一段用于测试截断边界的 Markdown 正文内容。\n\n"
    for _ in 0..<40 {
        bytes.append(Data(paragraph.utf8))
    }
    try bytes.write(to: fileURL)

    let head = try StreamReader.readHeadText(url: fileURL, maxTotalBytes: 256)
    try assertTrue(head.stoppedBySizeLimit, "should stop by maxTotalBytes")
    try assertTrue(head.hasMoreData, "should report hasMoreData")
    try assertTrue(head.text.hasPrefix("# 中文标题"), "should strip UTF-8 BOM cleanly")
    try assertTrue(!head.text.contains("\u{FFFD}"), "should trim incomplete UTF-8 sequences cleanly")
}

func testMarkdownFrontmatterAndNonFrontmatterRule() throws {
    let withFM = """
    ---
    title: "SpaceViewer 架构"
    author: Lynn
    tags: [swift, macos, quicklook]
    topics:
      - preview
      - markdown
    ---

    # 正文标题
    """
    let (entries, remainder) = MarkdownFormatter.extractFrontmatter(from: withFM)
    try assertEqual(entries.count, 4, "should parse 4 frontmatter entries")
    try assertEqual(entries[0], MarkdownFrontmatterEntry(key: "title", value: "SpaceViewer 架构"))
    try assertEqual(entries[1], MarkdownFrontmatterEntry(key: "author", value: "Lynn"))
    try assertEqual(entries[2], MarkdownFrontmatterEntry(key: "tags", value: "", tags: ["swift", "macos", "quicklook"]))
    try assertEqual(entries[3], MarkdownFrontmatterEntry(key: "topics", value: "", tags: ["preview", "markdown"]))
    try assertTrue(remainder.contains("# 正文标题"), "should preserve body after frontmatter")

    let plainRule = """
    ---

    Just a horizontal rule followed by prose.
    ---
    """
    let (emptyEntries, untouched) = MarkdownFormatter.extractFrontmatter(from: plainRule)
    try assertEqual(emptyEntries.count, 0, "should not mistake plain thematic break for frontmatter")
    try assertEqual(untouched, plainRule)
}

func testMarkdownGFMTablesTasksCalloutsAndCodeBlocks() throws {
    let md = """
    ---
    title: 测试文档
    tags: [doc, gfm]
    ---

    # 主标题

    | 左对齐 | 居中 | 右对齐 |
    | :--- | :---: | ---: |
    | 第一列 | | 第三列 |
    | **加粗** | `行内代码` | ~~删除~~ |

    - [x] 已完成任务
    - [ ] 待办任务

    3. 第三步
    4. 第四步

    > [!NOTE]
    > 这是一条 **重要提示**。

    > [!WARNING] 注意事项
    > 请勿跳过验证。

    ```swift
    let ok = 1 < 2 && true
    ```
    """

    let effective = SpaceViewerConfig.default.effective()
    let parsed = MarkdownFormatter.render(markdown: md, fileName: "demo.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: effective)

    try assertTrue(html.contains("<section class=\"frontmatter\""), "should render frontmatter section")
    try assertTrue(html.contains("<span class=\"fm-tag\">gfm</span>"), "should render frontmatter tags")
    try assertTrue(html.contains("<h1>主标题</h1>"), "should render h1")
    try assertTrue(html.contains("style=\"text-align:center\""), "should preserve center table alignment")
    try assertTrue(html.contains("style=\"text-align:right\""), "should preserve right table alignment")
    try assertTrue(html.contains("<td>第一列</td><td style=\"text-align:center\"></td><td style=\"text-align:right\">第三列</td>"), "should pad empty middle table cell without shifting columns")
    try assertTrue(html.contains("<ul class=\"task-list\">"), "should render task list")
    try assertTrue(html.contains("<li class=\"task-item is-checked\">"), "should mark completed task item")
    try assertTrue(html.contains("<ol start=\"3\">"), "should preserve ordered list start ordinal")
    try assertTrue(html.contains("<aside class=\"callout callout-note\">"), "should render NOTE callout")
    try assertTrue(html.contains("<aside class=\"callout callout-warning\">"), "should render WARNING callout")
    try assertTrue(html.contains("<span>注意事项</span>"), "should support custom callout title")
    try assertTrue(html.contains("<div class=\"code-lang\">swift</div>"), "should render code block language label")
    try assertTrue(html.contains("let ok = 1 &lt; 2 &amp;&amp; true"), "should escape code block contents")
}

func testMarkdownImagesPlaceholdersAndDataURI() throws {
    let md = """
    ![系统架构图](./docs/%E6%9E%B6%E6%9E%84.png)

    ![](./untitled.png)

    文中嵌入 ![图标](./assets/icon.png) 继续阅读。

    ![远端预览](https://example.com/media/banner.png)

    ![内联矢量](data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=)

    <p align="center"><img src="./logo.png" alt="项目徽标"></p>
    """

    let parsed = MarkdownFormatter.render(markdown: md, fileName: "images.md")
    let html = HTMLRenderer.renderMarkdown(parsed, config: SpaceViewerConfig.default.effective())

    try assertTrue(html.contains("<figure class=\"img-card\">"), "should render standalone image placeholder card")
    try assertTrue(html.contains("<div class=\"img-card-title\">系统架构图</div>"), "should display image alt as card title")
    try assertTrue(html.contains("./docs/架构.png"), "should percent-decode local path for display")
    try assertTrue(html.contains("<span class=\"img-card-kind\">Local image</span>"), "should tag local image")
    try assertTrue(html.contains("<div class=\"img-card-title\">untitled.png</div>"), "should fall back to filename when alt is empty")
    try assertTrue(!html.contains("\u{FFFC}"), "should strip object replacement character from empty-alt image")
    try assertTrue(html.contains("<span class=\"img-chip\""), "should render inline image as compact chip")
    try assertTrue(html.contains("<span class=\"img-card-kind\">Remote image</span>"), "should tag remote image")
    try assertTrue(html.contains("<img src=\"data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=\" alt=\"内联矢量\">"), "should render inline data URI image directly")
    try assertTrue(html.contains("<div class=\"img-card-title\">项目徽标</div>"), "should convert raw HTML <img> into placeholder card")
}

func testMarkdownHTMLSanitizationAndTruncatedFenceHealing() throws {
    let md = """
    <!-- invisible comment -->
    按下 <kbd>Space</kbd> 键<br>查看预览，[安全链接](https://apple.com) 与 [危险链接](javascript:alert(1))，以及 <script>alert(1)</script>。

    ```python
    def hello():
        return "unclosed fence due to truncation"
    """

    let config = SpaceViewerConfig(maxLines: 100, maxSizeKB: 64).effective()
    let parsed = MarkdownFormatter.render(
        markdown: md,
        fileName: "truncated.md",
        totalFileSize: 256 * 1024,
        bytesRead: 64 * 1024,
        stoppedBySizeLimit: true,
        hasMoreData: true
    )
    let html = HTMLRenderer.renderMarkdown(parsed, config: config)

    try assertTrue(!html.contains("invisible comment"), "should strip HTML comments")
    try assertTrue(html.contains("<kbd>Space</kbd>"), "should allow safe bare <kbd> tag")
    try assertTrue(html.contains("<br>"), "should allow <br> tag")
    try assertTrue(html.contains("<a href=\"https://apple.com\">安全链接</a>"), "should keep safe https links")
    try assertTrue(!html.contains("javascript:alert"), "should strip unsafe javascript: href")
    try assertTrue(html.contains("&lt;script&gt;"), "should escape unsafe <script> tags")
    try assertTrue(html.contains("<div class=\"code-lang\">python</div>"), "should heal truncated unclosed code fence")
    try assertTrue(html.contains("Showing first 64 KB"), "should show subtle truncation footnote")
}

func runShell(_ command: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let errPipe = Pipe()
    process.standardError = errPipe
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        throw TestFailure(description: "Shell command failed (\(process.terminationStatus)): \(command)\n\(err)")
    }
}

func makeRawZipData(entries: [(nameBytes: [UInt8], payload: [UInt8], flags: UInt16)]) -> Data {
    var out = Data()
    func u16(_ v: UInt16) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 2)) }
    func u32(_ v: UInt32) { var x = v.littleEndian; out.append(Data(bytes: &x, count: 4)) }

    var centralDir: [(offset: UInt32, nameBytes: [UInt8], payload: [UInt8], flags: UInt16)] = []
    for item in entries {
        let offset = UInt32(out.count)
        centralDir.append((offset, item.nameBytes, item.payload, item.flags))
        // Local File Header (method 0 = stored)
        u32(0x04034b50)
        u16(20)
        u16(item.flags)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(UInt32(item.payload.count))
        u32(UInt32(item.payload.count))
        u16(UInt16(item.nameBytes.count))
        u16(0)
        out.append(contentsOf: item.nameBytes)
        out.append(contentsOf: item.payload)
    }

    let cdOffset = UInt32(out.count)
    for item in centralDir {
        u32(0x02014b50)
        u16(20)
        u16(20)
        u16(item.flags)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(UInt32(item.payload.count))
        u32(UInt32(item.payload.count))
        u16(UInt16(item.nameBytes.count))
        u16(0)
        u16(0)
        u16(0)
        u16(0)
        u32(0)
        u32(item.offset)
        out.append(contentsOf: item.nameBytes)
    }
    let cdSize = UInt32(out.count) - cdOffset
    // EOCD
    u32(0x06054b50)
    u16(0)
    u16(0)
    u16(UInt16(entries.count))
    u16(UInt16(entries.count))
    u32(cdSize)
    u32(cdOffset)
    u16(0)
    return out
}

func testArchivePathDecoderUTF8AndGBKFallback() throws {
    let utf8Bytes = Array("文档/中文_😀.txt".utf8)
    try assertEqual(ArchivePathDecoder.decodeRawBytes(utf8Bytes), "文档/中文_😀.txt")

    // GB18030 bytes for "测试.txt"
    let gbkBytes: [UInt8] = [0xB2, 0xE2, 0xCA, 0xD4, 0x2E, 0x74, 0x78, 0x74]
    try assertEqual(ArchivePathDecoder.decodeRawBytes(gbkBytes), "测试.txt")
}

func testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation() throws {
    let entries: [ArchiveRawEntry] = [
        ArchiveRawEntry(path: "./__MACOSX/._README.md", kind: .file, size: 120),
        ArchiveRawEntry(path: ".DS_Store", kind: .file, size: 6148),
        ArchiveRawEntry(path: "src/._main.swift", kind: .file, size: 200),
        ArchiveRawEntry(path: "file10.txt", kind: .file, size: 100),
        ArchiveRawEntry(path: "file2.txt", kind: .file, size: 20),
        ArchiveRawEntry(path: "secret\\key.pem", kind: .file, size: 512, isEncrypted: true),
        ArchiveRawEntry(path: "secret\\sub\\token.txt", kind: .file, size: 64, isEncrypted: true),
        ArchiveRawEntry(path: "mixed/public.txt", kind: .file, size: 10, isEncrypted: false),
        ArchiveRawEntry(path: "mixed/private.txt", kind: .file, size: 10, isEncrypted: true),
        ArchiveRawEntry(path: "empty_dir/", kind: .directory)
    ]

    let built = ArchiveTreeBuilder.buildTree(from: entries)
    try assertEqual(built.fileCount, 6)
    try assertEqual(built.folderCount, 4) // empty_dir, mixed, secret, secret/sub
    try assertEqual(built.encryptedFileCount, 3)
    try assertTrue(!built.allEntriesEncrypted, "archive has unencrypted files")

    // Folders come before files, natural-sorted
    let topNames = built.nodes.map(\.name)
    try assertEqual(topNames, ["empty_dir", "mixed", "secret", "file2.txt", "file10.txt"])

    let mixed = built.nodes[1]
    try assertTrue(!mixed.isEncrypted, "mixed folder should not be fully grayed")
    try assertEqual(mixed.children.map(\.name), ["private.txt", "public.txt"])
    try assertTrue(mixed.children[0].isEncrypted, "private.txt should be encrypted")
    try assertTrue(!mixed.children[1].isEncrypted, "public.txt should not be encrypted")

    let secret = built.nodes[2]
    try assertTrue(secret.isEncrypted, "fully encrypted folder should propagate muted state")
    try assertTrue(secret.children[0].isEncrypted, "nested encrypted subfolder should propagate muted state")
}

func testArchiveReaderZipTarTarGzAnd7zRealArchives() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let srcDir = tempDir.appendingPathComponent("payload", isDirectory: true)
    let subDir = srcDir.appendingPathComponent("src/中文目录", isDirectory: true)
    let macNoiseDir = srcDir.appendingPathComponent("__MACOSX", isDirectory: true)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: macNoiseDir, withIntermediateDirectories: true)

    try Data("hello world".utf8).write(to: subDir.appendingPathComponent("说明.txt"))
    try Data("let x = 1\n".utf8).write(to: srcDir.appendingPathComponent("src/main.swift"))
    try Data("noise".utf8).write(to: srcDir.appendingPathComponent(".DS_Store"))
    try Data("noise".utf8).write(to: macNoiseDir.appendingPathComponent("._main.swift"))

    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)/payload' && zip -q -r ../demo.zip .")
    try runShell("cd '\(quoted)/payload' && tar -cf ../demo.tar .")
    try runShell("cd '\(quoted)/payload' && tar -czf ../demo.tar.gz .")
    try runShell("cd '\(quoted)/payload' && tar -cjf ../demo.tar.bz2 .")
    try runShell("cd '\(quoted)/payload' && tar -cJf ../demo.tar.xz .")
    try runShell("cd '\(quoted)/payload' && tar -cf ../demo.7z --format 7zip .")

    for name in ["demo.zip", "demo.tar", "demo.tar.gz", "demo.tar.bz2", "demo.tar.xz", "demo.7z"] {
        let archiveURL = tempDir.appendingPathComponent(name)
        let content = try ArchiveReader.load(url: archiveURL)
        guard case .archive(let data) = content else {
            throw TestFailure(description: "\(name) should decode as archive")
        }
        try assertEqual(data.fileCount, 2, "\(name) should contain 2 visible files")
        try assertTrue(data.filteredNoiseCount >= 2, "\(name) should filter __MACOSX and .DS_Store")

        let html = HTMLRenderer.renderArchive(data)
        try assertTrue(html.contains("<details class=\"folder\" open>"), "\(name) should render collapsible details tree")
        try assertTrue(html.contains("中文目录"), "\(name) should preserve Chinese directory name")
        try assertTrue(html.contains("说明.txt"), "\(name) should preserve Chinese file name")
        try assertTrue(!html.contains("__MACOSX"), "\(name) should hide __MACOSX")
        try assertTrue(!html.contains(".DS_Store"), "\(name) should hide .DS_Store")
        try assertTrue(!html.contains("<footer class=\"footnote\">"), "\(name) normal archive should have no footnote clutter")
    }
}

func testArchiveReaderWindowsGBKAndEncryptedZip() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Crafted ZIP with Windows GBK filename ("报告/测试.txt") and encrypted flag bit 0
    let gbkPath: [UInt8] = [0xB1, 0xA8, 0xB8, 0xE6, 0x2F, 0xB2, 0xE2, 0xCA, 0xD4, 0x2E, 0x74, 0x78, 0x74]
    let rawZip = makeRawZipData(entries: [
        (nameBytes: gbkPath, payload: Array("secret".utf8), flags: 0x0001)
    ])
    let gbkZipURL = tempDir.appendingPathComponent("gbk_enc.zip")
    try rawZip.write(to: gbkZipURL)

    let gbkContent = try ArchiveReader.load(url: gbkZipURL)
    guard case .archive(let gbkData) = gbkContent else {
        throw TestFailure(description: "gbk_enc.zip should decode as archive")
    }
    try assertEqual(gbkData.fileCount, 1)
    try assertTrue(gbkData.allEntriesEncrypted, "all entries should be marked encrypted")
    try assertEqual(gbkData.nodes.first?.name, "报告")
    try assertTrue(gbkData.nodes.first?.isEncrypted == true, "parent folder should inherit encrypted muted state")
    try assertEqual(gbkData.nodes.first?.children.first?.name, "测试.txt")

    let gbkHTML = HTMLRenderer.renderArchive(gbkData)
    try assertTrue(gbkHTML.contains("row-file is-encrypted"), "encrypted file row should be muted")
    try assertTrue(gbkHTML.contains("Encrypted archive"), "fully encrypted archive should show subtle footnote")

    // 2. Real partially-encrypted ZIP created via system `zip -P` (including encrypted __MACOSX/._* sidecar)
    let workDir = tempDir.appendingPathComponent("mix", isDirectory: true)
    try FileManager.default.createDirectory(at: workDir.appendingPathComponent("priv"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workDir.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
    try Data("secret".utf8).write(to: workDir.appendingPathComponent("priv/a.txt"))
    try Data("secret2".utf8).write(to: workDir.appendingPathComponent("b.txt"))
    try Data("noise".utf8).write(to: workDir.appendingPathComponent("__MACOSX/._b.txt"))
    try Data("public".utf8).write(to: workDir.appendingPathComponent("pub.txt"))
    let quoted = workDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && zip -q -r -P pass123 ../mixed.zip priv __MACOSX b.txt && zip -q -u ../mixed.zip pub.txt")

    let mixedContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("mixed.zip"))
    guard case .archive(let mixedData) = mixedContent else {
        throw TestFailure(description: "mixed.zip should decode as archive")
    }
    try assertEqual(mixedData.fileCount, 3, "encrypted __MACOSX sidecar should not drop sibling entries")
    try assertEqual(mixedData.encryptedFileCount, 2)
    try assertTrue(!mixedData.allEntriesEncrypted, "mixed.zip has an unencrypted file")
    let mixedHTML = HTMLRenderer.renderArchive(mixedData)
    try assertTrue(mixedHTML.contains("2 encrypted files dimmed"), "partial encryption should show count footnote")

    // 3. Header-encrypted rendering check (e.g. 7z -mhe=on)
    let hdrEnc = ArchivePreviewData(
        fileName: "locked.7z",
        formatName: "7-Zip",
        totalArchiveSize: 4096,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: true,
        isHeaderEncrypted: true,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 64,
        singleStreamFilter: nil
    )
    let hdrHTML = HTMLRenderer.renderArchive(hdrEnc)
    try assertTrue(hdrHTML.contains("Directory listing is encrypted and cannot be previewed"), "header-encrypted archive should show clean notice")
}

func testArchiveReaderBoundedLimitsAndStreamBudget() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Entry count cap and exact-boundary non-truncation
    let entriesDir = tempDir.appendingPathComponent("many", isDirectory: true)
    try FileManager.default.createDirectory(at: entriesDir, withIntermediateDirectories: true)
    for i in 1...6 {
        try Data("file \(i)".utf8).write(to: entriesDir.appendingPathComponent("f\(i).txt"))
    }
    let quoted = entriesDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && zip -q ../many.zip f*.txt")
    let manyZip = tempDir.appendingPathComponent("many.zip")

    let capped = try ArchiveReader.load(url: manyZip, limits: ArchiveScanLimits(maxEntries: 3))
    guard case .archive(let cappedData) = capped else {
        throw TestFailure(description: "many.zip should decode as archive")
    }
    try assertEqual(cappedData.fileCount, 3)
    try assertTrue(cappedData.stoppedByEntryLimit, "should stop at maxEntries=3")
    let cappedHTML = HTMLRenderer.renderArchive(cappedData)
    try assertTrue(cappedHTML.contains("entry limit"), "should emit entry-limit footnote")

    let exact = try ArchiveReader.load(url: manyZip, limits: ArchiveScanLimits(maxEntries: 6))
    guard case .archive(let exactData) = exact else {
        throw TestFailure(description: "many.zip should decode as archive")
    }
    try assertEqual(exactData.fileCount, 6)
    try assertTrue(!exactData.stoppedByEntryLimit, "exact count should not report false truncation")

    // 2. Compressed stream scan byte budget on a tar.gz with a large incompressible first file
    let bigDir = tempDir.appendingPathComponent("bigtar", isDirectory: true)
    try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
    var randomBytes = [UInt8](repeating: 0, count: 160 * 1024)
    var state: UInt64 = 0x9E3779B97F4A7C15
    for i in 0..<randomBytes.count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        randomBytes[i] = UInt8(truncatingIfNeeded: state >> 56)
    }
    try Data(randomBytes).write(to: bigDir.appendingPathComponent("01_weights.bin"))
    try Data("tail".utf8).write(to: bigDir.appendingPathComponent("02_tail.txt"))
    let quotedBig = bigDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quotedBig)' && tar -czf ../big.tar.gz 01_weights.bin 02_tail.txt")

    let budgeted = try ArchiveReader.load(
        url: tempDir.appendingPathComponent("big.tar.gz"),
        limits: ArchiveScanLimits(maxEntries: 100, maxScanBytes: 16 * 1024, maxScanDurationSeconds: 2.0)
    )
    guard case .archive(let budgetedData) = budgeted else {
        throw TestFailure(description: "big.tar.gz should decode as archive")
    }
    try assertTrue(budgetedData.stoppedByScanBudget, "should stop by compressed stream read budget")
    try assertEqual(budgetedData.fileCount, 1, "should keep first entry discovered before hitting budget")
    let budgetHTML = HTMLRenderer.renderArchive(budgetedData)
    try assertTrue(budgetHTML.contains("Scanned first"), "should show compressed-stream scan cap footnote")
}

func testArchiveReaderSingleCompressedStreamsAndEdgeCases() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Single-file .jsonl.gz reuses JSONL formatter
    let jsonlURL = tempDir.appendingPathComponent("events.jsonl")
    let jsonlText = "{\"id\":1,\"msg\":\"你好\"}\n{\"id\":2,\"msg\":\"世界\"}\n{\"id\":3,\"msg\":\"跳过\"}\n"
    try Data(jsonlText.utf8).write(to: jsonlURL)
    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    try runShell("cd '\(quoted)' && gzip -c events.jsonl > events.jsonl.gz")

    let effective = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()
    let gzJsonl = try ArchiveReader.load(url: tempDir.appendingPathComponent("events.jsonl.gz"), config: effective)
    guard case .jsonl(let parsedJSONL) = gzJsonl else {
        throw TestFailure(description: "events.jsonl.gz should route to JSONL preview")
    }
    try assertEqual(parsedJSONL.records.count, 2)
    try assertTrue(parsedJSONL.stoppedByLineLimit, "should honor max_lines on .jsonl.gz")
    try assertTrue(parsedJSONL.records[0].text.contains("你好"), "should decode UTF-8 JSONL inside gzip")

    // 2. Non-tar non-jsonl single compressed file (backup.sql.gz)
    try Data("SELECT 1;\n".utf8).write(to: tempDir.appendingPathComponent("backup.sql"))
    try runShell("cd '\(quoted)' && gzip -c backup.sql > backup.sql.gz")
    let gzSQL = try ArchiveReader.load(url: tempDir.appendingPathComponent("backup.sql.gz"), config: effective)
    guard case .archive(let sqlData) = gzSQL else {
        throw TestFailure(description: "backup.sql.gz should render as single-item archive")
    }
    try assertEqual(sqlData.fileCount, 1)
    try assertEqual(sqlData.nodes.first?.name, "backup.sql")
    try assertEqual(sqlData.singleStreamFilter, "gzip")
    let sqlHTML = HTMLRenderer.renderArchive(sqlData)
    try assertTrue(sqlHTML.contains("Single-file gzip stream"), "should explain single compressed stream")

    // 3. Noise-only archive
    let noiseDir = tempDir.appendingPathComponent("noise_only", isDirectory: true)
    try FileManager.default.createDirectory(at: noiseDir, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: noiseDir.appendingPathComponent(".DS_Store"))
    try runShell("cd '\(quoted)/noise_only' && zip -q ../noise_only.zip .DS_Store")
    let noiseContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("noise_only.zip"))
    guard case .archive(let noiseData) = noiseContent else {
        throw TestFailure(description: "noise_only.zip should decode as archive")
    }
    try assertTrue(noiseData.isEmpty, "noise-only archive should have empty visible tree")
    try assertEqual(noiseData.filteredNoiseCount, 1)
    let noiseHTML = HTMLRenderer.renderArchive(noiseData)
    try assertTrue(noiseHTML.contains("Only system metadata files"), "should explain filtered noise when empty")

    // 4. Corrupt / unrecognized file renamed .zip
    let corruptURL = tempDir.appendingPathComponent("broken.zip")
    try Data("this is definitely not a zip archive".utf8).write(to: corruptURL)
    var threwExpected = false
    do {
        _ = try ArchiveReader.load(url: corruptURL)
    } catch let err as ArchiveReadError {
        threwExpected = (err == .unrecognizedFormat)
    }
    try assertTrue(threwExpected, "corrupt non-archive file should throw unrecognizedFormat")
}

func testCSVParserQuotesGBKAndLimits() throws {
    let longText = String(repeating: "长", count: 60)
    let csv = "\u{FEFF}条目号,标题,说明,额外列\n"
        + "1,\"包含,逗号和\"\"引号\"\"\",\"第一行\n第二行\",extra1\n"
        + "2,普通文本,\"\(longText)\",extra2\n"
        + "3,第三条,短,extra3\n"
    let head = HeadBytesResult(
        data: Data(csv.utf8),
        totalFileSize: UInt64(csv.utf8.count),
        bytesRead: csv.utf8.count,
        truncatedBySizeLimit: false
    )
    let config = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()
    let parsed = CSVParser.parse(
        head: head,
        fileName: "table.csv.zip",
        isTSV: false,
        config: config,
        maxColumns: 3,
        maxCellChars: 20,
        sourceDescription: "From archive: table.csv",
        totalSizeLabelPrefix: "uncompressed"
    )
    try assertEqual(parsed.encodingName, "UTF-8")
    try assertEqual(parsed.headers?.map(\CSVCell.displayText), ["条目号", "标题", "说明"])
    try assertEqual(parsed.rows.count, 2)
    try assertEqual(parsed.displayedColumnCount, 3)
    try assertEqual(parsed.totalDetectedColumns, 4)
    try assertTrue(parsed.stoppedByLineLimit, "should stop by max_lines")
    try assertEqual(parsed.rows[0][1].displayText, "包含,逗号和\"引号\"")
    try assertEqual(parsed.rows[0][2].displayText, "第一行\n第二行")
    try assertTrue(parsed.rows[1][2].isTruncated, "long cell should be truncated")

    let html = HTMLRenderer.renderCSV(parsed, config: config)
    try assertTrue(html.contains("<table class=\"csv-table\">"), "should render monochrome CSV table")
    try assertTrue(html.contains("cell-expand"), "should render details expansion for truncated cell")
    try assertTrue(html.contains("From archive: table.csv"), "should include archive origin footnote")
    try assertTrue(html.contains("Showing 3 of 4 columns"), "should mention clipped columns in footnote")

    // GB18030/GBK decoding + byte-budget partial tail row drop
    let gbkText = "条目号,标注员,团队\n18,陈琴,整数智能\n19,王娜娜,云杉众测\n20,半截"
    let gbEncodingRaw = CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
    )
    let gbData = try unwrap(gbkText.data(using: String.Encoding(rawValue: gbEncodingRaw)), "encode GB18030")
    let gbkHead = HeadBytesResult(
        data: gbData,
        totalFileSize: 4096,
        bytesRead: gbData.count,
        truncatedBySizeLimit: true
    )
    let gbkParsed = CSVParser.parse(head: gbkHead, fileName: "gbk.csv.zip", config: config)
    try assertEqual(gbkParsed.encodingName, "GB18030/GBK")
    try assertEqual(gbkParsed.headers?.map(\CSVCell.displayText), ["条目号", "标注员", "团队"])
    try assertEqual(gbkParsed.rows.count, 2, "truncated partial tail row should be dropped cleanly")
    try assertEqual(gbkParsed.rows[0].map(\CSVCell.displayText), ["18", "陈琴", "整数智能"])
    let gbkHTML = HTMLRenderer.renderCSV(gbkParsed, config: config)
    try assertTrue(gbkHTML.contains("GB18030/GBK"), "should show encoding in footnote when non-UTF-8")
}

func testArchiveSingleFileJSONLZipAndCSVZip() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    let effective = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()

    // 1. Single-file books.jsonl.zip with Finder __MACOSX noise -> directly previewed as JSONL
    let jsonlWork = tempDir.appendingPathComponent("jsonl_zip_src", isDirectory: true)
    try FileManager.default.createDirectory(at: jsonlWork.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
    let jsonlBody = "{\"isbn\":\"1\",\"title\":\"中文第一条\"}\n{\"isbn\":\"2\",\"title\":\"中文第二条\"}\n{\"isbn\":\"3\",\"title\":\"跳过\"}\n"
    try Data(jsonlBody.utf8).write(to: jsonlWork.appendingPathComponent("books.jsonl"))
    try Data("appledouble".utf8).write(to: jsonlWork.appendingPathComponent("__MACOSX/._books.jsonl"))
    try runShell("cd '\(quoted)/jsonl_zip_src' && zip -q -r ../books.jsonl.zip .")

    let jsonlZipContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("books.jsonl.zip"), config: effective)
    guard case .jsonl(let parsedJSONL) = jsonlZipContent else {
        throw TestFailure(description: "books.jsonl.zip should route directly to JSONL preview")
    }
    try assertEqual(parsedJSONL.records.count, 2)
    try assertTrue(parsedJSONL.stoppedByLineLimit, "should respect max_lines inside jsonl.zip")
    try assertEqual(parsedJSONL.sourceDescription, "From archive: books.jsonl")
    let jsonlZipHTML = HTMLRenderer.renderJSONL(parsedJSONL, config: effective)
    try assertTrue(jsonlZipHTML.contains("中文第一条"), "should format UTF-8 JSONL from zip")
    try assertTrue(jsonlZipHTML.contains("From archive: books.jsonl"), "should include archive source footnote")

    // 2. Single-file CSV wrapped inside a single directory + .DS_Store -> directly previewed as CSV
    let csvWork = tempDir.appendingPathComponent("csv_zip_src/export", isDirectory: true)
    try FileManager.default.createDirectory(at: csvWork, withIntermediateDirectories: true)
    let csvBody = "条目号,标注员,状态\n18,陈琴,已标注\n21,王娜娜,已标注\n25,吴念,待审\n"
    try Data(csvBody.utf8).write(to: csvWork.appendingPathComponent("report.csv"))
    try Data("ds".utf8).write(to: tempDir.appendingPathComponent("csv_zip_src/.DS_Store"))
    try runShell("cd '\(quoted)/csv_zip_src' && zip -q -r ../report.csv.zip .")

    let csvZipContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("report.csv.zip"), config: effective)
    guard case .csv(let parsedCSV) = csvZipContent else {
        throw TestFailure(description: "report.csv.zip should route directly to CSV preview")
    }
    try assertEqual(parsedCSV.headers?.map(\CSVCell.displayText), ["条目号", "标注员", "状态"])
    try assertEqual(parsedCSV.rows.count, 2)
    try assertTrue(parsedCSV.stoppedByLineLimit, "should respect max_lines inside csv.zip")
    try assertEqual(parsedCSV.sourceDescription, "From archive: export/report.csv")
    let csvZipHTML = HTMLRenderer.renderCSV(parsedCSV, config: effective)
    try assertTrue(csvZipHTML.contains("From archive: export/report.csv"), "should show wrapped entry path in footnote")
    try assertTrue(csvZipHTML.contains("陈琴"), "should render Chinese CSV cells from zip")

    // 3. Single-file compressed stream: report.csv.gz -> directly previewed as CSV
    try Data(csvBody.utf8).write(to: tempDir.appendingPathComponent("stream.csv"))
    try runShell("cd '\(quoted)' && gzip -c stream.csv > stream.csv.gz")
    let gzCSVContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("stream.csv.gz"), config: effective)
    guard case .csv(let gzCSV) = gzCSVContent else {
        throw TestFailure(description: "stream.csv.gz should route directly to CSV preview")
    }
    try assertEqual(gzCSV.rows.count, 2)
    try assertEqual(gzCSV.sourceDescription, "From gzip stream")

    // 4. Multi-file archive containing CSV + JSONL -> must stay as archive directory tree
    let multiWork = tempDir.appendingPathComponent("multi_src", isDirectory: true)
    try FileManager.default.createDirectory(at: multiWork, withIntermediateDirectories: true)
    try Data(csvBody.utf8).write(to: multiWork.appendingPathComponent("a.csv"))
    try Data(jsonlBody.utf8).write(to: multiWork.appendingPathComponent("b.jsonl"))
    try runShell("cd '\(quoted)/multi_src' && zip -q -r ../multi.zip .")

    let multiContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("multi.zip"), config: effective)
    guard case .archive(let multiArchive) = multiContent else {
        throw TestFailure(description: "multi.zip with 2 files should remain an archive tree preview")
    }
    try assertEqual(multiArchive.fileCount, 2)

    // 5. Encrypted single-file CSV zip -> must remain encrypted archive tree without error
    let encWork = tempDir.appendingPathComponent("enc_csv_src", isDirectory: true)
    try FileManager.default.createDirectory(at: encWork, withIntermediateDirectories: true)
    try Data(csvBody.utf8).write(to: encWork.appendingPathComponent("secret.csv"))
    try runShell("cd '\(quoted)/enc_csv_src' && zip -q -P pass123 ../secret.csv.zip secret.csv")

    let encContent = try ArchiveReader.load(url: tempDir.appendingPathComponent("secret.csv.zip"), config: effective)
    guard case .archive(let encArchive) = encContent else {
        throw TestFailure(description: "encrypted secret.csv.zip should remain an encrypted archive tree")
    }
    try assertTrue(encArchive.allEntriesEncrypted, "encrypted single-file csv.zip should stay muted")
}

func testArchiveSinglePassDirectPreviewAndScanBudget() throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let quoted = tempDir.path.replacingOccurrences(of: "'", with: "'\\''")
    let effective = SpaceViewerConfig(maxLines: 2, maxSizeKB: 64).effective()

    // 1. Single-file .jsonl across zip, 7z, tar, tar.gz, tar.bz2, tar.xz with Finder noise
    let jsonlSrc = tempDir.appendingPathComponent("single_jsonl", isDirectory: true)
    try FileManager.default.createDirectory(at: jsonlSrc.appendingPathComponent("__MACOSX"), withIntermediateDirectories: true)
    let jsonlBody = "{\"id\":1,\"name\":\"第一条\"}\n{\"id\":2,\"name\":\"第二条\"}\n{\"id\":3,\"name\":\"第三条\"}\n"
    try Data(jsonlBody.utf8).write(to: jsonlSrc.appendingPathComponent("events.jsonl"))
    try Data("noise".utf8).write(to: jsonlSrc.appendingPathComponent("__MACOSX/._events.jsonl"))
    try Data("noise".utf8).write(to: jsonlSrc.appendingPathComponent(".DS_Store"))

    try runShell("cd '\(quoted)/single_jsonl' && zip -q -r ../single.zip .")
    try runShell("cd '\(quoted)/single_jsonl' && tar -cf ../single.tar .")
    try runShell("cd '\(quoted)/single_jsonl' && tar -czf ../single.tar.gz .")
    try runShell("cd '\(quoted)/single_jsonl' && tar -cjf ../single.tar.bz2 .")
    try runShell("cd '\(quoted)/single_jsonl' && tar -cJf ../single.tar.xz .")
    try runShell("cd '\(quoted)/single_jsonl' && tar -cf ../single.7z --format 7zip .")

    for name in ["single.zip", "single.tar", "single.tar.gz", "single.tar.bz2", "single.tar.xz", "single.7z"] {
        let url = tempDir.appendingPathComponent(name)
        let result = try ArchiveReader.loadWithDiagnostics(url: url, config: effective)
        guard case .jsonl(let parsed) = result.content else {
            throw TestFailure(description: "\(name) should render directly as JSONL in a single pass")
        }
        try assertEqual(parsed.records.count, 2, "\(name) should respect max_lines")
        try assertTrue(parsed.stoppedByLineLimit, "\(name) should report line limit truncation")
        try assertEqual(parsed.sourceDescription, "From archive: events.jsonl", "\(name) should preserve archive entry source")
        try assertEqual(result.diagnostics.readerOpenCount, 1, "\(name) should open libarchive exactly once")
        try assertEqual(result.diagnostics.rewindCount, 0, "\(name) should perform zero fd rewinds")
    }

    // 2. Single-file .tsv inside a single wrapper folder across compressed container formats
    let tsvSrc = tempDir.appendingPathComponent("single_tsv/export", isDirectory: true)
    try FileManager.default.createDirectory(at: tsvSrc, withIntermediateDirectories: true)
    let tsvBody = "id\tmetric\tvalue\n1\tlatency\t12\n2\tbytes\t4096\n3\tignored\t99\n"
    try Data(tsvBody.utf8).write(to: tsvSrc.appendingPathComponent("metrics.tsv"))
    try runShell("cd '\(quoted)/single_tsv' && zip -q -r ../wrapped_tsv.zip export")
    try runShell("cd '\(quoted)/single_tsv' && tar -czf ../wrapped_tsv.tar.gz export")
    try runShell("cd '\(quoted)/single_tsv' && tar -cf ../wrapped_tsv.7z --format 7zip export")

    for name in ["wrapped_tsv.zip", "wrapped_tsv.tar.gz", "wrapped_tsv.7z"] {
        let url = tempDir.appendingPathComponent(name)
        let result = try ArchiveReader.loadWithDiagnostics(url: url, config: effective)
        guard case .csv(let parsed) = result.content else {
            throw TestFailure(description: "\(name) should render directly as TSV/CSV in a single pass")
        }
        try assertEqual(parsed.headers?.map(\CSVCell.displayText), ["id", "metric", "value"])
        try assertEqual(parsed.rows.count, 2)
        try assertTrue(parsed.stoppedByLineLimit, "\(name) should respect max_lines")
        try assertEqual(parsed.sourceDescription, "From archive: export/metrics.tsv")
        try assertEqual(result.diagnostics.readerOpenCount, 1, "\(name) should open libarchive exactly once")
        try assertEqual(result.diagnostics.rewindCount, 0, "\(name) should perform zero fd rewinds")
    }

    // 3. Single-pass scan budget regression: large incompressible-ish single-file .tar.gz
    // Must complete in <= 1x archive size with 1 reader open and 0 rewinds (fails if Pass 2 is reintroduced).
    let largeSrc = tempDir.appendingPathComponent("large_single", isDirectory: true)
    try FileManager.default.createDirectory(at: largeSrc, withIntermediateDirectories: true)
    let hexChars = Array("0123456789abcdef")
    var state: UInt64 = 0xD1B54A32D192ED03
    var largeJSONL = ""
    largeJSONL.reserveCapacity(140 * 1024)
    for row in 1...1200 {
        var token = ""
        token.reserveCapacity(96)
        for _ in 0..<48 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let b = Int((state >> 56) & 0xFF)
            token.append(hexChars[b >> 4])
            token.append(hexChars[b & 0x0F])
        }
        largeJSONL += "{\"row\":\(row),\"blob\":\"\(token)\"}\n"
    }
    try Data(largeJSONL.utf8).write(to: largeSrc.appendingPathComponent("large.jsonl"))
    try runShell("cd '\(quoted)/large_single' && tar -czf ../large.jsonl.tar.gz large.jsonl")

    let largeTarGzURL = tempDir.appendingPathComponent("large.jsonl.tar.gz")
    let archiveSize = Int64(StreamReader.fileSize(of: largeTarGzURL))
    try assertTrue(archiveSize > 48 * 1024, "large.jsonl.tar.gz should exceed 32 KiB probe buffer (got \(archiveSize))")

    let singlePassResult = try ArchiveReader.loadWithDiagnostics(
        url: largeTarGzURL,
        config: effective,
        limits: ArchiveScanLimits(maxEntries: 100, maxScanBytes: archiveSize, maxScanDurationSeconds: 5.0)
    )
    guard case .jsonl(let largeParsed) = singlePassResult.content else {
        throw TestFailure(description: "large.jsonl.tar.gz should render directly as JSONL within a single scan budget")
    }
    try assertEqual(largeParsed.records.count, 2)
    try assertTrue(largeParsed.stoppedByLineLimit, "large.jsonl.tar.gz should honor max_lines")
    try assertEqual(largeParsed.sourceDescription, "From archive: large.jsonl")
    try assertEqual(singlePassResult.diagnostics.readerOpenCount, 1, "must open libarchive only once")
    try assertEqual(singlePassResult.diagnostics.rewindCount, 0, "must not rewind fd for a second pass")
    try assertTrue(
        singlePassResult.diagnostics.totalBytesRead <= archiveSize,
        "single-pass scan must read at most 1x archive size (read \(singlePassResult.diagnostics.totalBytesRead) > \(archiveSize))"
    )
    try assertTrue(!singlePassResult.diagnostics.stoppedByScanBudget, "should not trip scan budget when budget covers 1 pass")

    // Tight scan budget on the same archive must fall back cleanly to .archive with stoppedByScanBudget == true
    let tightResult = try ArchiveReader.loadWithDiagnostics(
        url: largeTarGzURL,
        config: effective,
        limits: ArchiveScanLimits(maxEntries: 100, maxScanBytes: 16 * 1024, maxScanDurationSeconds: 5.0)
    )
    guard case .archive(let tightArchive) = tightResult.content else {
        throw TestFailure(description: "over-budget single-file tar.gz should fall back to archive tree")
    }
    try assertTrue(tightArchive.stoppedByScanBudget, "should report stoppedByScanBudget")
    try assertEqual(tightArchive.fileCount, 1)
    try assertEqual(tightResult.diagnostics.readerOpenCount, 1)
    try assertEqual(tightResult.diagnostics.rewindCount, 0)

    // 4. Multi-file tar.gz starting with .jsonl discards speculative buffer on entry 2
    let multiTarSrc = tempDir.appendingPathComponent("multi_tar", isDirectory: true)
    try FileManager.default.createDirectory(at: multiTarSrc, withIntermediateDirectories: true)
    try Data(jsonlBody.utf8).write(to: multiTarSrc.appendingPathComponent("01_first.jsonl"))
    try Data("second file\n".utf8).write(to: multiTarSrc.appendingPathComponent("02_second.txt"))
    try runShell("cd '\(quoted)/multi_tar' && tar -czf ../multi_first_jsonl.tar.gz 01_first.jsonl 02_second.txt")

    let multiTarResult = try ArchiveReader.loadWithDiagnostics(
        url: tempDir.appendingPathComponent("multi_first_jsonl.tar.gz"),
        config: effective
    )
    guard case .archive(let multiTarArchive) = multiTarResult.content else {
        throw TestFailure(description: "multi-file archive starting with .jsonl should fall back to archive tree")
    }
    try assertEqual(multiTarArchive.fileCount, 2)
    try assertEqual(multiTarResult.diagnostics.readerOpenCount, 1)
    try assertEqual(multiTarResult.diagnostics.rewindCount, 0)

    // 5. Duplicate-path ZIP entries discard speculative preview and fall back to archive tree
    let dupZipData = makeRawZipData(entries: [
        (nameBytes: Array("dup.jsonl".utf8), payload: Array("{\"v\":1}\n".utf8), flags: 0),
        (nameBytes: Array("dup.jsonl".utf8), payload: Array("{\"v\":2}\n".utf8), flags: 0)
    ])
    let dupZipURL = tempDir.appendingPathComponent("dup.jsonl.zip")
    try dupZipData.write(to: dupZipURL)
    let dupResult = try ArchiveReader.loadWithDiagnostics(url: dupZipURL, config: effective)
    guard case .archive(let dupArchive) = dupResult.content else {
        throw TestFailure(description: "duplicate-path archive should discard speculative preview and return archive tree")
    }
    try assertEqual(dupArchive.fileCount, 1)
    try assertEqual(dupResult.diagnostics.readerOpenCount, 1)
    try assertEqual(dupResult.diagnostics.rewindCount, 0)

    // 6. Archive with .jsonl + symlink discards speculative preview and falls back to archive tree
    let symSrc = tempDir.appendingPathComponent("sym_tar", isDirectory: true)
    try FileManager.default.createDirectory(at: symSrc, withIntermediateDirectories: true)
    try Data(jsonlBody.utf8).write(to: symSrc.appendingPathComponent("01_data.jsonl"))
    try FileManager.default.createSymbolicLink(
        atPath: symSrc.appendingPathComponent("02_link").path,
        withDestinationPath: "01_data.jsonl"
    )
    try runShell("cd '\(quoted)/sym_tar' && tar -czf ../jsonl_with_symlink.tar.gz 01_data.jsonl 02_link")

    let symResult = try ArchiveReader.loadWithDiagnostics(
        url: tempDir.appendingPathComponent("jsonl_with_symlink.tar.gz"),
        config: effective
    )
    guard case .archive(let symArchive) = symResult.content else {
        throw TestFailure(description: "archive containing .jsonl + symlink should return archive tree")
    }
    try assertEqual(symArchive.fileCount, 2)
    try assertEqual(symResult.diagnostics.readerOpenCount, 1)
    try assertEqual(symResult.diagnostics.rewindCount, 0)

    // 7. Entry limit reached on 2-file archive starting with .csv falls back to archive tree
    let capSrc = tempDir.appendingPathComponent("cap_csv", isDirectory: true)
    try FileManager.default.createDirectory(at: capSrc, withIntermediateDirectories: true)
    try Data("a,b\n1,2\n".utf8).write(to: capSrc.appendingPathComponent("01_first.csv"))
    try Data("extra".utf8).write(to: capSrc.appendingPathComponent("02_second.txt"))
    try runShell("cd '\(quoted)/cap_csv' && zip -q ../cap_csv.zip 01_first.csv 02_second.txt")

    let capResult = try ArchiveReader.loadWithDiagnostics(
        url: tempDir.appendingPathComponent("cap_csv.zip"),
        config: effective,
        limits: ArchiveScanLimits(maxEntries: 1)
    )
    guard case .archive(let capArchive) = capResult.content else {
        throw TestFailure(description: "archive hitting maxEntries should fall back to archive tree")
    }
    try assertTrue(capArchive.stoppedByEntryLimit, "should report stoppedByEntryLimit")
    try assertEqual(capArchive.fileCount, 1)
    try assertEqual(capResult.diagnostics.readerOpenCount, 1)
    try assertEqual(capResult.diagnostics.rewindCount, 0)
}

func testPreviewSizeEstimatorContentHuggingAndBounds() throws {
    let config = SpaceViewerConfig.default.effective()

    // 1. JSONL: empty -> compact, short -> compact, typical books -> tighter width & tall height, wide -> clamped
    let emptyJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: [], totalFileSize: 0, bytesRead: 0, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "empty.jsonl",
        config: config
    )
    try assertEqual(PreviewSizeEstimator.estimateJSONL(emptyJSONL, config: config), PreviewSizeEstimator.emptySize)

    let shortLine = HeadLine(lineNumber: 1, data: Data(#"{"id":1,"ok":true}"#.utf8), truncatedByLineLimit: false, truncatedBySizeLimit: false)
    let shortJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: [shortLine], totalFileSize: 18, bytesRead: 18, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "short.jsonl",
        config: config
    )
    let shortJSONLSize = PreviewSizeEstimator.estimateJSONL(shortJSONL, config: config)
    try assertEqual(shortJSONLSize.width, 460.0, "short JSONL should hug min width")
    try assertEqual(shortJSONLSize.height, 260.0, "short JSONL should hug min height")

    var tallLines: [HeadLine] = []
    for i in 1...12 {
        let payload = #"{"isbn":"9787547714416","uri":"tos://dev-bucket/徐洋/pdf/data/book_1886_20261207/pdf/9787547714416.pdf","title":"中文书名 \#(i)"}"#
        tallLines.append(HeadLine(lineNumber: i, data: Data(payload.utf8), truncatedByLineLimit: false, truncatedBySizeLimit: false))
    }
    let tallJSONL = JSONLFormatter.format(
        head: HeadLinesResult(lines: tallLines, totalFileSize: 2048, bytesRead: 2048, stoppedByLineLimit: false, stoppedBySizeLimit: false, hasMoreData: false),
        fileName: "books.jsonl",
        config: config
    )
    let tallJSONLSize = PreviewSizeEstimator.estimateJSONL(tallJSONL, config: config)
    try assertTrue(tallJSONLSize.width >= 620 && tallJSONLSize.width <= 760, "typical JSONL should hug record width without excess right whitespace (got \(tallJSONLSize.width))")
    try assertEqual(tallJSONLSize.height, 880.0, "multi-record JSONL should expand to tall portrait comfort")

    // 2. Markdown: short note -> compact, long prose -> 760x880, wide code block -> wider up to 860
    let shortMD = MarkdownFormatter.render(markdown: "# 纪要\n\n- 确认发布\n- 更新文档\n", fileName: "note.md")
    let shortMDSize = PreviewSizeEstimator.estimateMarkdown(shortMD)
    try assertEqual(shortMDSize.width, 500.0, "short Markdown note should open compactly")
    try assertTrue(shortMDSize.height <= 320.0, "short Markdown note should not waste vertical space (got \(shortMDSize.height))")

    let longParagraph = String(repeating: "这是一段用于测试长文档排版的 Markdown 正文内容。", count: 8) + "\n\n"
    let longMD = MarkdownFormatter.render(markdown: "# 长文档\n\n" + String(repeating: longParagraph, count: 14), fileName: "doc.md")
    let longMDSize = PreviewSizeEstimator.estimateMarkdown(longMD)
    try assertEqual(longMDSize.width, 760.0, "standard prose Markdown should hug 760px measure without dead side margins")
    try assertEqual(longMDSize.height, 880.0, "long Markdown should expand to 880px height")

    let wideCodeLine = "let veryLongConfigurationIdentifier = SpaceViewerPreviewConfiguration(maxLines: 100, maxSizeKB: 512, enableArchiveDirectPreview: true)"
    let wideCodeMD = MarkdownFormatter.render(markdown: "```swift\n\(wideCodeLine)\n```\n", fileName: "code.md")
    let wideCodeMDSize = PreviewSizeEstimator.estimateMarkdown(wideCodeMD)
    try assertTrue(wideCodeMDSize.width > 760.0 && wideCodeMDSize.width <= 860.0, "wide code Markdown should widen smoothly up to 860px (got \(wideCodeMDSize.width))")

    // 3. Archive: encrypted/empty -> 420x220, short -> compact width, deep/long -> wider & tall
    let hdrEnc = ArchivePreviewData(
        fileName: "locked.7z",
        formatName: "7-Zip",
        totalArchiveSize: 1024,
        nodes: [],
        fileCount: 0,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: true,
        isHeaderEncrypted: true,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 64,
        singleStreamFilter: nil
    )
    try assertEqual(PreviewSizeEstimator.estimateArchive(hdrEnc), PreviewCanvasSize(width: 420, height: 220))

    let smallNodes = [
        ArchiveTreeNode(name: "README.md", kind: .file, size: 1024),
        ArchiveTreeNode(name: "main.swift", kind: .file, size: 2048)
    ]
    let smallArchive = ArchivePreviewData(
        fileName: "small.zip",
        formatName: "ZIP",
        totalArchiveSize: 2048,
        nodes: smallNodes,
        fileCount: 2,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 2048,
        singleStreamFilter: nil
    )
    let smallArchiveSize = PreviewSizeEstimator.estimateArchive(smallArchive)
    try assertEqual(smallArchiveSize.width, 440.0, "small archive should avoid giant blank gap between name and size")
    try assertEqual(smallArchiveSize.height, 240.0, "small archive should stay compact vertically")

    let manyNodes = (1...45).map { idx in
        ArchiveTreeNode(name: "dataset_partition_2026_12_batch_\(idx)_normalized.parquet", kind: .file, size: UInt64(idx * 4096))
    }
    let bigArchive = ArchivePreviewData(
        fileName: "big.zip",
        formatName: "ZIP",
        totalArchiveSize: 409600,
        nodes: manyNodes,
        fileCount: 45,
        folderCount: 0,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 409600,
        singleStreamFilter: nil
    )
    let bigArchiveSize = PreviewSizeEstimator.estimateArchive(bigArchive)
    try assertTrue(bigArchiveSize.width > smallArchiveSize.width && bigArchiveSize.width <= 780.0, "longer archive names should hug content within bounds (got \(bigArchiveSize.width))")
    try assertEqual(bigArchiveSize.height, 880.0, "many-entry archive should expand to tall height")

    let deepNode = ArchiveTreeNode(
        name: "workspace_archive_root",
        kind: .directory,
        children: [
            ArchiveTreeNode(
                name: "sub_folder_level_1",
                kind: .directory,
                children: [
                    ArchiveTreeNode(
                        name: "sub_folder_level_2",
                        kind: .directory,
                        children: [
                            ArchiveTreeNode(name: "very_long_chinese_and_english_dataset_report_2026_12_10_中文汇总报告_final.parquet", kind: .file, size: 10_485_760)
                        ]
                    )
                ]
            )
        ]
    )
    let deepArchive = ArchivePreviewData(
        fileName: "deep.zip",
        formatName: "ZIP",
        totalArchiveSize: 10_485_760,
        nodes: [deepNode],
        fileCount: 1,
        folderCount: 3,
        encryptedFileCount: 0,
        allEntriesEncrypted: false,
        isHeaderEncrypted: false,
        filteredNoiseCount: 0,
        stoppedByEntryLimit: false,
        stoppedByScanBudget: false,
        bytesScanned: 10_485_760,
        singleStreamFilter: nil
    )
    let deepArchiveSize = PreviewSizeEstimator.estimateArchive(deepArchive)
    try assertTrue(deepArchiveSize.width >= 580.0 && deepArchiveSize.width <= 780.0, "deeply nested wide archive should widen smoothly without excessive margin (got \(deepArchiveSize.width))")

    // 4. CSV: empty -> emptySize, non-empty -> hugs column widths & tall height
    let csvLines = (1...50).map { i in
        "s3://tcao-video-15m/000388/Data/100011001\(i).mp4,s3://tcao-video-15m/000388/Data/161311001\(i).mp4,0.99196047"
    }
    let csvText = "source_path,duplicate_of,cosine_similarity\n" + csvLines.joined(separator: "\n") + "\n"
    let csvParsed = CSVParser.parse(
        head: HeadBytesResult(data: Data(csvText.utf8), totalFileSize: UInt64(csvText.utf8.count), bytesRead: csvText.utf8.count, truncatedBySizeLimit: false),
        fileName: "duplicates.csv.zip",
        config: config
    )
    let csvSize = PreviewSizeEstimator.estimateCSV(csvParsed)
    try assertTrue(csvSize.width >= 560 && csvSize.width <= 760, "3-col CSV should hug columns tightly (got \(csvSize.width))")
    try assertEqual(csvSize.height, 880.0, "50-row CSV should open tall")
}

let cases: [(String, () throws -> Void)] = [
    ("testConfigPartialAndFlexibleMaxSizeDecoding", testConfigPartialAndFlexibleMaxSizeDecoding),
    ("testConfigRoundTripSaveLoad", testConfigRoundTripSaveLoad),
    ("testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes", testJSONLPreservesKeyOrderUnescapesUnicodeAndKeepsSlashes),
    ("testJSONLMaxLinesAndMonochromeHTMLRendering", testJSONLMaxLinesAndMonochromeHTMLRendering),
    ("testJSONLSingleLineByteCapTrimsUTF8Cleanly", testJSONLSingleLineByteCapTrimsUTF8Cleanly),
    ("testMarkdownHeadTextTruncationAndBOM", testMarkdownHeadTextTruncationAndBOM),
    ("testMarkdownFrontmatterAndNonFrontmatterRule", testMarkdownFrontmatterAndNonFrontmatterRule),
    ("testMarkdownGFMTablesTasksCalloutsAndCodeBlocks", testMarkdownGFMTablesTasksCalloutsAndCodeBlocks),
    ("testMarkdownImagesPlaceholdersAndDataURI", testMarkdownImagesPlaceholdersAndDataURI),
    ("testMarkdownHTMLSanitizationAndTruncatedFenceHealing", testMarkdownHTMLSanitizationAndTruncatedFenceHealing),
    ("testArchivePathDecoderUTF8AndGBKFallback", testArchivePathDecoderUTF8AndGBKFallback),
    ("testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation", testArchiveTreeBuilderSortingNoiseAndEncryptionPropagation),
    ("testArchiveReaderZipTarTarGzAnd7zRealArchives", testArchiveReaderZipTarTarGzAnd7zRealArchives),
    ("testArchiveReaderWindowsGBKAndEncryptedZip", testArchiveReaderWindowsGBKAndEncryptedZip),
    ("testArchiveReaderBoundedLimitsAndStreamBudget", testArchiveReaderBoundedLimitsAndStreamBudget),
    ("testArchiveReaderSingleCompressedStreamsAndEdgeCases", testArchiveReaderSingleCompressedStreamsAndEdgeCases),
    ("testCSVParserQuotesGBKAndLimits", testCSVParserQuotesGBKAndLimits),
    ("testArchiveSingleFileJSONLZipAndCSVZip", testArchiveSingleFileJSONLZipAndCSVZip),
    ("testArchiveSinglePassDirectPreviewAndScanBudget", testArchiveSinglePassDirectPreviewAndScanBudget),
    ("testPreviewSizeEstimatorContentHuggingAndBounds", testPreviewSizeEstimatorContentHuggingAndBounds)
]

var failed = 0
for (name, fn) in cases {
    do {
        try fn()
        print("PASS  \(name)")
    } catch {
        failed += 1
        print("FAIL  \(name): \(error)")
    }
}

if failed > 0 {
    print("\n\(failed) of \(cases.count) test(s) failed.")
    exit(1)
} else {
    print("\nAll \(cases.count) tests passed.")
}
