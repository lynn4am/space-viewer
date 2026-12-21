import CoreFoundation
import Darwin
import Foundation

public struct ArchiveScanLimits: Sendable, Equatable {
    public let maxEntries: Int
    public let maxScanBytes: Int64
    public let maxDecompressedScanBytes: Int64
    public let maxScanDurationSeconds: Double
    public let maxPathBytes: Int
    public let maxDepth: Int
    public let maxTreeNodes: Int

    public static let `default` = ArchiveScanLimits(
        maxEntries: SpaceViewerConstants.defaultArchiveMaxEntries,
        maxScanBytes: SpaceViewerConstants.defaultArchiveMaxScanBytes,
        maxDecompressedScanBytes: SpaceViewerConstants.defaultArchiveMaxDecompressedScanBytes,
        maxScanDurationSeconds: SpaceViewerConstants.defaultArchiveMaxScanDurationSeconds,
        maxPathBytes: SpaceViewerConstants.defaultArchiveMaxPathBytes,
        maxDepth: SpaceViewerConstants.defaultArchiveMaxDepth,
        maxTreeNodes: SpaceViewerConstants.defaultArchiveMaxTreeNodes
    )

    public init(
        maxEntries: Int = SpaceViewerConstants.defaultArchiveMaxEntries,
        maxScanBytes: Int64 = SpaceViewerConstants.defaultArchiveMaxScanBytes,
        maxDecompressedScanBytes: Int64 = SpaceViewerConstants.defaultArchiveMaxDecompressedScanBytes,
        maxScanDurationSeconds: Double = SpaceViewerConstants.defaultArchiveMaxScanDurationSeconds,
        maxPathBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes,
        maxDepth: Int = SpaceViewerConstants.defaultArchiveMaxDepth,
        maxTreeNodes: Int = SpaceViewerConstants.defaultArchiveMaxTreeNodes
    ) {
        self.maxEntries = max(1, maxEntries)
        self.maxScanBytes = max(4096, maxScanBytes)
        self.maxDecompressedScanBytes = max(4096, maxDecompressedScanBytes)
        self.maxScanDurationSeconds = max(0.05, maxScanDurationSeconds)
        self.maxPathBytes = max(64, maxPathBytes)
        self.maxDepth = max(1, maxDepth)
        self.maxTreeNodes = max(1, maxTreeNodes)
    }
}

public enum ArchiveEntryKind: Sendable, Equatable {
    case directory
    case file
    case symlink(target: String?)
}

public struct ArchiveRawEntry: Sendable, Equatable {
    public let path: String
    public let kind: ArchiveEntryKind
    public let size: UInt64?
    public let isEncrypted: Bool

    public init(path: String, kind: ArchiveEntryKind, size: UInt64? = nil, isEncrypted: Bool = false) {
        self.path = path
        self.kind = kind
        self.size = size
        self.isEncrypted = isEncrypted
    }
}

public struct ArchiveTreeNode: Sendable, Equatable {
    public let name: String
    public let kind: ArchiveEntryKind
    public let size: UInt64?
    public let isEncrypted: Bool
    public let children: [ArchiveTreeNode]

    public init(
        name: String,
        kind: ArchiveEntryKind,
        size: UInt64? = nil,
        isEncrypted: Bool = false,
        children: [ArchiveTreeNode] = []
    ) {
        self.name = name
        self.kind = kind
        self.size = size
        self.isEncrypted = isEncrypted
        self.children = children
    }

    public var isDirectory: Bool {
        if case .directory = kind { return true }
        return false
    }
}

public struct ArchivePreviewData: Sendable, Equatable {
    public let fileName: String
    public let formatName: String
    public let totalArchiveSize: UInt64
    public let nodes: [ArchiveTreeNode]
    public let fileCount: Int
    public let folderCount: Int
    public let encryptedFileCount: Int
    public let allEntriesEncrypted: Bool
    public let isHeaderEncrypted: Bool
    public let filteredNoiseCount: Int
    public let stoppedByEntryLimit: Bool
    public let stoppedByScanBudget: Bool
    public let stoppedByNodeLimit: Bool
    public let truncatedDepth: Bool
    public let bytesScanned: Int64
    public let singleStreamFilter: String?

    public init(
        fileName: String,
        formatName: String,
        totalArchiveSize: UInt64,
        nodes: [ArchiveTreeNode],
        fileCount: Int,
        folderCount: Int,
        encryptedFileCount: Int,
        allEntriesEncrypted: Bool,
        isHeaderEncrypted: Bool,
        filteredNoiseCount: Int,
        stoppedByEntryLimit: Bool,
        stoppedByScanBudget: Bool,
        bytesScanned: Int64,
        singleStreamFilter: String?,
        stoppedByNodeLimit: Bool = false,
        truncatedDepth: Bool = false
    ) {
        self.fileName = fileName
        self.formatName = formatName
        self.totalArchiveSize = totalArchiveSize
        self.nodes = nodes
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.encryptedFileCount = encryptedFileCount
        self.allEntriesEncrypted = allEntriesEncrypted
        self.isHeaderEncrypted = isHeaderEncrypted
        self.filteredNoiseCount = filteredNoiseCount
        self.stoppedByEntryLimit = stoppedByEntryLimit
        self.stoppedByScanBudget = stoppedByScanBudget
        self.stoppedByNodeLimit = stoppedByNodeLimit
        self.truncatedDepth = truncatedDepth
        self.bytesScanned = bytesScanned
        self.singleStreamFilter = singleStreamFilter
    }

    public var isEmpty: Bool {
        nodes.isEmpty
    }

    public var hasEncryptedContent: Bool {
        isHeaderEncrypted || encryptedFileCount > 0 || allEntriesEncrypted
    }
}

public enum ArchivePreviewContent: Sendable {
    case archive(ArchivePreviewData)
    case jsonl(JSONLPreviewData)
    case csv(CSVPreviewData)
}

public enum ArchiveReadError: LocalizedError, Equatable {
    case libraryUnavailable
    case cannotOpenFile(String)
    case unrecognizedFormat
    case corruptedArchive(String)

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            return "System libarchive is unavailable"
        case .cannotOpenFile(let msg):
            return "Unable to open file: \(msg)"
        case .unrecognizedFormat:
            return "Unsupported archive format or corrupted file"
        case .corruptedArchive(let msg):
            return msg.isEmpty ? "Failed to read archive or file is corrupted" : msg
        }
    }
}

// MARK: - Path Decoding (UTF-8 -> GB18030 -> Big5 -> Shift-JIS -> Latin-1)

public enum ArchivePathDecoder {
    private static let fallbackEncodings: [String.Encoding] = {
        let cfEncodings: [CFStringEncodings] = [
            .GB_18030_2000,
            .big5,
            .shiftJIS
        ]
        var list: [String.Encoding] = cfEncodings.compactMap { cfEnc in
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
            guard nsEnc != UInt(kCFStringEncodingInvalidId) else { return nil }
            return String.Encoding(rawValue: nsEnc)
        }
        list.append(.isoLatin1)
        return list
    }()

    public static func decodeRawBytes(
        _ bytes: [UInt8],
        maxBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes
    ) -> String {
        guard !bytes.isEmpty else { return "" }
        let limit = max(1, maxBytes)
        let bounded: [UInt8]
        if bytes.count > limit {
            let trimmed = StreamReader.trimIncompleteUTF8Tail(Data(bytes.prefix(limit)))
            bounded = Array(trimmed)
        } else {
            bounded = bytes
        }
        guard !bounded.isEmpty else { return "" }
        if let utf8 = String(bytes: bounded, encoding: .utf8) {
            return utf8
        }
        let data = Data(bounded)
        for encoding in fallbackEncodings {
            if let decoded = String(data: data, encoding: encoding), !decoded.isEmpty {
                return decoded
            }
        }
        return String(decoding: bounded, as: UTF8.self)
    }

    fileprivate static func decodeCString(
        _ ptr: UnsafePointer<CChar>?,
        maxBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes
    ) -> String? {
        guard let ptr else { return nil }
        let limit = max(1, maxBytes)
        let len = strnlen(ptr, limit)
        guard len > 0 else { return "" }
        let raw = UnsafeRawBufferPointer(start: ptr, count: len)
        if len == limit && ptr[limit] != 0 {
            let trimmed = StreamReader.trimIncompleteUTF8Tail(Data(raw))
            return decodeRawBytes(Array(trimmed), maxBytes: limit)
        }
        return decodeRawBytes(Array(raw), maxBytes: limit)
    }

    fileprivate static func decodeUTF8CString(
        _ ptr: UnsafePointer<CChar>?,
        maxBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes
    ) -> String? {
        guard let ptr else { return nil }
        let limit = max(1, maxBytes)
        let len = strnlen(ptr, limit)
        guard len > 0 else { return "" }
        let raw = UnsafeRawBufferPointer(start: ptr, count: len)
        if len == limit && ptr[limit] != 0 {
            let trimmed = StreamReader.trimIncompleteUTF8Tail(Data(raw))
            return String(decoding: trimmed, as: UTF8.self)
        }
        return String(decoding: raw, as: UTF8.self)
    }
}

// MARK: - Tree Builder & Finder Noise Filtering

public enum ArchiveTreeBuilder {
    public struct BuildResult: Sendable, Equatable {
        public let nodes: [ArchiveTreeNode]
        public let fileCount: Int
        public let folderCount: Int
        public let encryptedFileCount: Int
        public let allEntriesEncrypted: Bool
        public let stoppedByNodeLimit: Bool
        public let truncatedDepth: Bool

        public init(
            nodes: [ArchiveTreeNode],
            fileCount: Int,
            folderCount: Int,
            encryptedFileCount: Int,
            allEntriesEncrypted: Bool,
            stoppedByNodeLimit: Bool = false,
            truncatedDepth: Bool = false
        ) {
            self.nodes = nodes
            self.fileCount = fileCount
            self.folderCount = folderCount
            self.encryptedFileCount = encryptedFileCount
            self.allEntriesEncrypted = allEntriesEncrypted
            self.stoppedByNodeLimit = stoppedByNodeLimit
            self.truncatedDepth = truncatedDepth
        }
    }

    public static func normalizePath(_ rawPath: String) -> (components: [String], hasTrailingSlash: Bool) {
        let unified = rawPath.replacingOccurrences(of: "\\", with: "/")
        let hasTrailingSlash = unified.hasSuffix("/")
        var components: [String] = []
        for part in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            components.append(String(part))
        }
        return (components, hasTrailingSlash)
    }

    public static func isFinderNoise(components: [String]) -> Bool {
        guard !components.isEmpty else { return true }
        if components.contains("__MACOSX") {
            return true
        }
        if let last = components.last {
            if last == ".DS_Store" {
                return true
            }
            if last.hasPrefix("._") && last.count > 2 {
                return true
            }
        }
        return false
    }

    public static func buildTree(
        from entries: [ArchiveRawEntry],
        limits: ArchiveScanLimits = .default
    ) -> BuildResult {
        let maxDepth = max(1, limits.maxDepth)
        let maxTreeNodes = max(1, limits.maxTreeNodes)
        let root = MutableNode(name: "", kind: .directory)
        var totalNodes = 0
        var stoppedByNodeLimit = false
        var truncatedDepth = false

        for entry in entries {
            let (rawComponents, hasTrailingSlash) = normalizePath(entry.path)
            guard !rawComponents.isEmpty else { continue }
            guard !isFinderNoise(components: rawComponents) else { continue }

            let effectiveKind: ArchiveEntryKind
            if hasTrailingSlash, case .file = entry.kind {
                effectiveKind = .directory
            } else {
                effectiveKind = entry.kind
            }

            let components: [String]
            if rawComponents.count > maxDepth {
                truncatedDepth = true
                let leaf = rawComponents[rawComponents.count - 1]
                if maxDepth == 1 {
                    components = ["…/\(leaf)"]
                } else {
                    var collapsed: [String] = []
                    collapsed.reserveCapacity(maxDepth)
                    collapsed.append(contentsOf: rawComponents.prefix(maxDepth - 2))
                    collapsed.append("…")
                    collapsed.append(leaf)
                    components = collapsed
                }
            } else {
                components = rawComponents
            }

            var current = root
            var hitNodeLimit = false
            if components.count > 1 {
                for dirName in components.dropLast() {
                    if let existing = current.childrenByName[dirName] {
                        if !existing.isDirectory {
                            existing.kind = .directory
                            existing.size = nil
                        }
                        current = existing
                    } else if totalNodes < maxTreeNodes {
                        let dir = MutableNode(name: dirName, kind: .directory)
                        current.childrenByName[dirName] = dir
                        totalNodes += 1
                        current = dir
                    } else {
                        stoppedByNodeLimit = true
                        hitNodeLimit = true
                        break
                    }
                }
            }

            if hitNodeLimit {
                continue
            }

            let leafName = components[components.count - 1]
            switch effectiveKind {
            case .directory:
                if let existing = current.childrenByName[leafName] {
                    if !existing.isDirectory {
                        existing.kind = .directory
                        existing.size = nil
                    }
                    if entry.isEncrypted {
                        existing.explicitlyEncrypted = true
                    }
                } else if totalNodes < maxTreeNodes {
                    let dirNode = MutableNode(
                        name: leafName,
                        kind: .directory,
                        explicitlyEncrypted: entry.isEncrypted
                    )
                    current.childrenByName[leafName] = dirNode
                    totalNodes += 1
                } else {
                    stoppedByNodeLimit = true
                }
            case .file, .symlink:
                if let existing = current.childrenByName[leafName] {
                    if !existing.isDirectory {
                        existing.kind = effectiveKind
                        existing.size = entry.size
                        existing.explicitlyEncrypted = existing.explicitlyEncrypted || entry.isEncrypted
                    }
                } else if totalNodes < maxTreeNodes {
                    let leaf = MutableNode(
                        name: leafName,
                        kind: effectiveKind,
                        size: entry.size,
                        explicitlyEncrypted: entry.isEncrypted
                    )
                    current.childrenByName[leafName] = leaf
                    totalNodes += 1
                } else {
                    stoppedByNodeLimit = true
                }
            }
        }

        struct FreezeFrame {
            let node: MutableNode
            let children: [MutableNode]
            var nextChildIndex: Int
            var frozenChildren: [ArchiveTreeNode]
        }

        var fileCount = 0
        var folderCount = 0
        var encryptedFileCount = 0

        func freezeIterative(
            startingAt startNode: MutableNode,
            fileCount: inout Int,
            folderCount: inout Int,
            encryptedFileCount: inout Int
        ) -> ArchiveTreeNode {
            if !startNode.isDirectory {
                fileCount += 1
                if startNode.explicitlyEncrypted {
                    encryptedFileCount += 1
                }
                return ArchiveTreeNode(
                    name: startNode.name,
                    kind: startNode.kind,
                    size: startNode.size,
                    isEncrypted: startNode.explicitlyEncrypted,
                    children: []
                )
            }

            var initialFrame = FreezeFrame(
                node: startNode,
                children: Array(startNode.childrenByName.values),
                nextChildIndex: 0,
                frozenChildren: []
            )
            initialFrame.frozenChildren.reserveCapacity(initialFrame.children.count)
            var stack: [FreezeFrame] = [initialFrame]

            while !stack.isEmpty {
                let topIdx = stack.count - 1
                if stack[topIdx].nextChildIndex < stack[topIdx].children.count {
                    let child = stack[topIdx].children[stack[topIdx].nextChildIndex]
                    stack[topIdx].nextChildIndex += 1

                    if child.isDirectory {
                        var childFrame = FreezeFrame(
                            node: child,
                            children: Array(child.childrenByName.values),
                            nextChildIndex: 0,
                            frozenChildren: []
                        )
                        childFrame.frozenChildren.reserveCapacity(childFrame.children.count)
                        stack.append(childFrame)
                    } else {
                        fileCount += 1
                        if child.explicitlyEncrypted {
                            encryptedFileCount += 1
                        }
                        let frozenLeaf = ArchiveTreeNode(
                            name: child.name,
                            kind: child.kind,
                            size: child.size,
                            isEncrypted: child.explicitlyEncrypted,
                            children: []
                        )
                        stack[topIdx].frozenChildren.append(frozenLeaf)
                    }
                } else {
                    let completed = stack.removeLast()
                    // Clear mutable children in post-order to prevent recursive ARC deallocation.
                    completed.node.childrenByName.removeAll(keepingCapacity: false)

                    let sortedChildren = completed.frozenChildren.sorted(by: compareNodes)
                    let effectiveEncrypted: Bool
                    if completed.node.explicitlyEncrypted {
                        effectiveEncrypted = true
                    } else if !sortedChildren.isEmpty {
                        effectiveEncrypted = sortedChildren.allSatisfy(\.isEncrypted)
                    } else {
                        effectiveEncrypted = false
                    }

                    folderCount += 1
                    let frozenDir = ArchiveTreeNode(
                        name: completed.node.name,
                        kind: .directory,
                        size: nil,
                        isEncrypted: effectiveEncrypted,
                        children: sortedChildren
                    )

                    if stack.isEmpty {
                        return frozenDir
                    } else {
                        stack[stack.count - 1].frozenChildren.append(frozenDir)
                    }
                }
            }

            return ArchiveTreeNode(name: startNode.name, kind: .directory)
        }

        let topMutableNodes = Array(root.childrenByName.values)
        root.childrenByName.removeAll(keepingCapacity: false)

        var topNodes: [ArchiveTreeNode] = []
        topNodes.reserveCapacity(topMutableNodes.count)
        for node in topMutableNodes {
            topNodes.append(
                freezeIterative(
                    startingAt: node,
                    fileCount: &fileCount,
                    folderCount: &folderCount,
                    encryptedFileCount: &encryptedFileCount
                )
            )
        }
        topNodes.sort(by: compareNodes)

        let allEncrypted: Bool
        if fileCount > 0 {
            allEncrypted = (encryptedFileCount == fileCount)
        } else if !topNodes.isEmpty {
            allEncrypted = topNodes.allSatisfy(\.isEncrypted)
        } else {
            allEncrypted = false
        }

        return BuildResult(
            nodes: topNodes,
            fileCount: fileCount,
            folderCount: folderCount,
            encryptedFileCount: encryptedFileCount,
            allEntriesEncrypted: allEncrypted,
            stoppedByNodeLimit: stoppedByNodeLimit,
            truncatedDepth: truncatedDepth
        )
    }

    private static func compareNodes(_ lhs: ArchiveTreeNode, _ rhs: ArchiveTreeNode) -> Bool {
        if lhs.isDirectory != rhs.isDirectory {
            return lhs.isDirectory
        }
        let cmp = lhs.name.localizedStandardCompare(rhs.name)
        if cmp != .orderedSame {
            return cmp == .orderedAscending
        }
        return lhs.name < rhs.name
    }

    private final class MutableNode {
        let name: String
        var kind: ArchiveEntryKind
        var size: UInt64?
        var explicitlyEncrypted: Bool
        var childrenByName: [String: MutableNode] = [:]

        var isDirectory: Bool {
            if case .directory = kind { return true }
            return false
        }

        init(
            name: String,
            kind: ArchiveEntryKind,
            size: UInt64? = nil,
            explicitlyEncrypted: Bool = false
        ) {
            self.name = name
            self.kind = kind
            self.size = size
            self.explicitlyEncrypted = explicitlyEncrypted
        }
    }
}

// MARK: - Dynamic libarchive.2.dylib Loader & Bounded Reader

private final class LibArchiveLibrary: @unchecked Sendable {
    typealias ReadCallback = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeRawPointer?>?) -> Int
    typealias SeekCallback = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int64, Int32) -> Int64
    typealias SkipCallback = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int64) -> Int64

    static let archiveEOF: Int32 = 1
    static let archiveOK: Int32 = 0
    static let archiveWarn: Int32 = -20

    static let shared: LibArchiveLibrary? = LibArchiveLibrary()

    private let handle: UnsafeMutableRawPointer

    let readNew: @convention(c) () -> OpaquePointer?
    let readFree: @convention(c) (OpaquePointer?) -> Int32
    let supportFormatZip: @convention(c) (OpaquePointer?) -> Int32
    let supportFormat7zip: @convention(c) (OpaquePointer?) -> Int32
    let supportFormatTar: @convention(c) (OpaquePointer?) -> Int32
    let supportFormatEmpty: @convention(c) (OpaquePointer?) -> Int32
    let supportFormatRaw: @convention(c) (OpaquePointer?) -> Int32
    let supportFilterGzip: @convention(c) (OpaquePointer?) -> Int32
    let supportFilterBzip2: @convention(c) (OpaquePointer?) -> Int32
    let supportFilterXZ: @convention(c) (OpaquePointer?) -> Int32
    let supportFilterLZMA: @convention(c) (OpaquePointer?) -> Int32
    let supportFilterCompress: @convention(c) (OpaquePointer?) -> Int32
    let setOptions: @convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Int32
    let setReadCallback: @convention(c) (OpaquePointer?, ReadCallback?) -> Int32
    let setSeekCallback: @convention(c) (OpaquePointer?, SeekCallback?) -> Int32
    let setSkipCallback: @convention(c) (OpaquePointer?, SkipCallback?) -> Int32
    let setCallbackData: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Int32
    let readOpen1: @convention(c) (OpaquePointer?) -> Int32
    let readNextHeader: @convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>?) -> Int32
    let readData: @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int) -> Int
    let formatName: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let filterName: @convention(c) (OpaquePointer?, Int32) -> UnsafePointer<CChar>?
    let hasEncryptedEntries: @convention(c) (OpaquePointer?) -> Int32
    let errorString: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let entryPathname: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let entryPathnameUTF8: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let entrySymlink: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let entrySymlinkUTF8: @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    let entryFiletype: @convention(c) (OpaquePointer?) -> mode_t
    let entrySize: @convention(c) (OpaquePointer?) -> Int64
    let entrySizeIsSet: @convention(c) (OpaquePointer?) -> Int32
    let entryIsEncrypted: @convention(c) (OpaquePointer?) -> Int32
    let entryIsDataEncrypted: @convention(c) (OpaquePointer?) -> Int32
    let entryIsMetadataEncrypted: @convention(c) (OpaquePointer?) -> Int32

    private init?() {
        guard let h = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }
        self.handle = h

        func load<T>(_ name: String, as type: T.Type) -> T? {
            guard let sym = dlsym(h, name) else { return nil }
            return unsafeBitCast(sym, to: type)
        }

        guard
            let readNew = load("archive_read_new", as: (@convention(c) () -> OpaquePointer?).self),
            let readFree = load("archive_read_free", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFormatZip = load("archive_read_support_format_zip", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFormat7zip = load("archive_read_support_format_7zip", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFormatTar = load("archive_read_support_format_tar", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFormatEmpty = load("archive_read_support_format_empty", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFormatRaw = load("archive_read_support_format_raw", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFilterGzip = load("archive_read_support_filter_gzip", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFilterBzip2 = load("archive_read_support_filter_bzip2", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFilterXZ = load("archive_read_support_filter_xz", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFilterLZMA = load("archive_read_support_filter_lzma", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let supportFilterCompress = load("archive_read_support_filter_compress", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let setOptions = load("archive_read_set_options", as: (@convention(c) (OpaquePointer?, UnsafePointer<CChar>?) -> Int32).self),
            let setReadCallback = load("archive_read_set_read_callback", as: (@convention(c) (OpaquePointer?, ReadCallback?) -> Int32).self),
            let setSeekCallback = load("archive_read_set_seek_callback", as: (@convention(c) (OpaquePointer?, SeekCallback?) -> Int32).self),
            let setSkipCallback = load("archive_read_set_skip_callback", as: (@convention(c) (OpaquePointer?, SkipCallback?) -> Int32).self),
            let setCallbackData = load("archive_read_set_callback_data", as: (@convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Int32).self),
            let readOpen1 = load("archive_read_open1", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let readNextHeader = load("archive_read_next_header", as: (@convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>?) -> Int32).self),
            let readData = load("archive_read_data", as: (@convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int) -> Int).self),
            let formatName = load("archive_format_name", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let filterName = load("archive_filter_name", as: (@convention(c) (OpaquePointer?, Int32) -> UnsafePointer<CChar>?).self),
            let hasEncryptedEntries = load("archive_read_has_encrypted_entries", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let errorString = load("archive_error_string", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let entryPathname = load("archive_entry_pathname", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let entryPathnameUTF8 = load("archive_entry_pathname_utf8", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let entrySymlink = load("archive_entry_symlink", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let entrySymlinkUTF8 = load("archive_entry_symlink_utf8", as: (@convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?).self),
            let entryFiletype = load("archive_entry_filetype", as: (@convention(c) (OpaquePointer?) -> mode_t).self),
            let entrySize = load("archive_entry_size", as: (@convention(c) (OpaquePointer?) -> Int64).self),
            let entrySizeIsSet = load("archive_entry_size_is_set", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let entryIsEncrypted = load("archive_entry_is_encrypted", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let entryIsDataEncrypted = load("archive_entry_is_data_encrypted", as: (@convention(c) (OpaquePointer?) -> Int32).self),
            let entryIsMetadataEncrypted = load("archive_entry_is_metadata_encrypted", as: (@convention(c) (OpaquePointer?) -> Int32).self)
        else {
            dlclose(h)
            return nil
        }

        self.readNew = readNew
        self.readFree = readFree
        self.supportFormatZip = supportFormatZip
        self.supportFormat7zip = supportFormat7zip
        self.supportFormatTar = supportFormatTar
        self.supportFormatEmpty = supportFormatEmpty
        self.supportFormatRaw = supportFormatRaw
        self.supportFilterGzip = supportFilterGzip
        self.supportFilterBzip2 = supportFilterBzip2
        self.supportFilterXZ = supportFilterXZ
        self.supportFilterLZMA = supportFilterLZMA
        self.supportFilterCompress = supportFilterCompress
        self.setOptions = setOptions
        self.setReadCallback = setReadCallback
        self.setSeekCallback = setSeekCallback
        self.setSkipCallback = setSkipCallback
        self.setCallbackData = setCallbackData
        self.readOpen1 = readOpen1
        self.readNextHeader = readNextHeader
        self.readData = readData
        self.formatName = formatName
        self.filterName = filterName
        self.hasEncryptedEntries = hasEncryptedEntries
        self.errorString = errorString
        self.entryPathname = entryPathname
        self.entryPathnameUTF8 = entryPathnameUTF8
        self.entrySymlink = entrySymlink
        self.entrySymlinkUTF8 = entrySymlinkUTF8
        self.entryFiletype = entryFiletype
        self.entrySize = entrySize
        self.entrySizeIsSet = entrySizeIsSet
        self.entryIsEncrypted = entryIsEncrypted
        self.entryIsDataEncrypted = entryIsDataEncrypted
        self.entryIsMetadataEncrypted = entryIsMetadataEncrypted
    }
}

private final class BoundedReadContext {
    let fd: Int32
    let fileSize: Int64
    let maxScanBytes: Int64
    let maxDecompressedScanBytes: Int64
    let probeMaxBytes: Int64
    let deadlineNs: UInt64
    let buffer: UnsafeMutableRawPointer
    let bufferSize: Int = 32_768

    var enforceBudget: Bool = false
    var probeBytesRead: Int64 = 0
    var scanBytesRead: Int64 = 0
    var decompressedBytesRead: Int64 = 0
    var stoppedByBudget: Bool = false

    var isDeadlineExceeded: Bool {
        DispatchTime.now().uptimeNanoseconds >= deadlineNs
    }

    var remainingDecompressedBytes: Int64 {
        max(0, maxDecompressedScanBytes - decompressedBytesRead)
    }

    init(
        fd: Int32,
        fileSize: Int64,
        maxScanBytes: Int64,
        maxDecompressedScanBytes: Int64,
        maxDurationSeconds: Double,
        deadlineNs: UInt64? = nil
    ) {
        self.fd = fd
        self.fileSize = fileSize
        self.maxScanBytes = maxScanBytes
        self.maxDecompressedScanBytes = max(0, maxDecompressedScanBytes)
        self.probeMaxBytes = max(maxScanBytes, 512 * 1024)
        if let deadlineNs {
            self.deadlineNs = deadlineNs
        } else {
            let durationNs = UInt64(max(0.05, maxDurationSeconds) * 1_000_000_000.0)
            self.deadlineNs = DispatchTime.now().uptimeNanoseconds &+ durationNs
        }
        self.buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
    }

    deinit {
        buffer.deallocate()
    }
}

private let boundedReadCallback: LibArchiveLibrary.ReadCallback = { _, clientData, outBuffer in
    guard let clientData else { return -1 }
    let ctx = Unmanaged<BoundedReadContext>.fromOpaque(clientData).takeUnretainedValue()

    let currentRead = ctx.enforceBudget ? ctx.scanBytesRead : ctx.probeBytesRead
    let activeLimit = ctx.enforceBudget ? ctx.maxScanBytes : ctx.probeMaxBytes
    if ctx.stoppedByBudget || currentRead >= activeLimit || ctx.isDeadlineExceeded {
        ctx.stoppedByBudget = true
        return 0
    }

    let remaining = activeLimit - currentRead
    let toRead = Int(min(Int64(ctx.bufferSize), remaining))
    let count = Darwin.read(ctx.fd, ctx.buffer, toRead)
    if count > 0 {
        if ctx.enforceBudget {
            ctx.scanBytesRead += Int64(count)
        } else {
            ctx.probeBytesRead += Int64(count)
        }
        outBuffer?.pointee = UnsafeRawPointer(ctx.buffer)
    }
    return count
}

private let boundedSeekCallback: LibArchiveLibrary.SeekCallback = { _, clientData, offset, whence in
    guard let clientData else { return -1 }
    let ctx = Unmanaged<BoundedReadContext>.fromOpaque(clientData).takeUnretainedValue()
    if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
        ctx.stoppedByBudget = true
        return -1
    }
    return Int64(Darwin.lseek(ctx.fd, off_t(offset), whence))
}

private let boundedSkipCallback: LibArchiveLibrary.SkipCallback = { _, clientData, request in
    guard let clientData, request > 0 else { return 0 }
    let ctx = Unmanaged<BoundedReadContext>.fromOpaque(clientData).takeUnretainedValue()
    if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
        ctx.stoppedByBudget = true
        return 0
    }
    let current = Int64(Darwin.lseek(ctx.fd, 0, SEEK_CUR))
    guard current >= 0 else { return 0 }
    let target = ArchiveReader.clampedSkipTarget(current: current, request: request, fileSize: ctx.fileSize)
    guard target > current else { return 0 }
    let moved = Int64(Darwin.lseek(ctx.fd, off_t(target), SEEK_SET))
    guard moved >= current else { return 0 }
    return moved - current
}

// MARK: - Public ArchiveReader

public enum ArchiveReader {
    public static func clampedSkipTarget(current: Int64, request: Int64, fileSize: Int64) -> Int64 {
        guard current >= 0 else { return 0 }
        guard request > 0, current < fileSize else { return current }
        let remaining = fileSize - current
        let delta = min(request, remaining)
        return current + delta
    }
    public static func load(
        url: URL,
        config: EffectivePreviewConfig = SpaceViewerConfig.default.effective(),
        limits: ArchiveScanLimits = .default
    ) throws -> ArchivePreviewContent {
        guard let lib = LibArchiveLibrary.shared else {
            throw ArchiveReadError.libraryUnavailable
        }

        let fd = Darwin.open(url.path, O_RDONLY)
        if fd < 0 {
            let errMsg = String(cString: strerror(errno))
            throw ArchiveReadError.cannotOpenFile(errMsg)
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let errMsg = String(cString: strerror(errno))
            throw ArchiveReadError.cannotOpenFile(errMsg)
        }

        let fileSize = UInt64(max(0, st.st_size))
        let fileName = url.lastPathComponent

        if fileSize == 0 {
            return .archive(
                ArchivePreviewData(
                    fileName: fileName,
                    formatName: "",
                    totalArchiveSize: 0,
                    nodes: [],
                    fileCount: 0,
                    folderCount: 0,
                    encryptedFileCount: 0,
                    allEntriesEncrypted: false,
                    isHeaderEncrypted: false,
                    filteredNoiseCount: 0,
                    stoppedByEntryLimit: false,
                    stoppedByScanBudget: false,
                    bytesScanned: 0,
                    singleStreamFilter: nil
                )
            )
        }

        guard let archive = lib.readNew() else {
            throw ArchiveReadError.libraryUnavailable
        }
        defer { _ = lib.readFree(archive) }

        _ = lib.supportFormatZip(archive)
        _ = lib.supportFormat7zip(archive)
        _ = lib.supportFormatTar(archive)
        _ = lib.supportFormatEmpty(archive)
        _ = lib.supportFormatRaw(archive)

        _ = lib.supportFilterGzip(archive)
        _ = lib.supportFilterBzip2(archive)
        _ = lib.supportFilterXZ(archive)
        _ = lib.supportFilterLZMA(archive)
        _ = lib.supportFilterCompress(archive)
        // Prevent libarchive from decompressing/decrypting __MACOSX/._* AppleDouble payloads
        // (which fails on encrypted macOS ZIPs); ArchiveTreeBuilder filters Finder noise directly.
        _ = lib.setOptions(archive, "zip:!mac-ext")

        let ctx = BoundedReadContext(
            fd: fd,
            fileSize: Int64(fileSize),
            maxScanBytes: limits.maxScanBytes,
            maxDecompressedScanBytes: limits.maxDecompressedScanBytes,
            maxDurationSeconds: limits.maxScanDurationSeconds
        )

        _ = lib.setReadCallback(archive, boundedReadCallback)
        _ = lib.setSeekCallback(archive, boundedSeekCallback)
        _ = lib.setSkipCallback(archive, boundedSkipCallback)
        _ = lib.setCallbackData(archive, Unmanaged.passUnretained(ctx).toOpaque())

        let openRC = lib.readOpen1(archive)
        if openRC != LibArchiveLibrary.archiveOK && openRC != LibArchiveLibrary.archiveWarn {
            let err = currentErrorString(lib, archive)
            if isEncryptionError(err) || lib.hasEncryptedEntries(archive) > 0 {
                return .archive(makeHeaderEncryptedData(fileName: fileName, totalSize: fileSize, bytesScanned: ctx.probeBytesRead))
            }
            if ctx.stoppedByBudget {
                return .archive(
                    ArchivePreviewData(
                        fileName: fileName,
                        formatName: "",
                        totalArchiveSize: fileSize,
                        nodes: [],
                        fileCount: 0,
                        folderCount: 0,
                        encryptedFileCount: 0,
                        allEntriesEncrypted: false,
                        isHeaderEncrypted: false,
                        filteredNoiseCount: 0,
                        stoppedByEntryLimit: false,
                        stoppedByScanBudget: true,
                        bytesScanned: ctx.probeBytesRead,
                        singleStreamFilter: nil
                    )
                )
            }
            throw ArchiveReadError.corruptedArchive(err)
        }

        // Format probing has completed; enforce the caller's scan budget on entry traversal.
        ctx.enforceBudget = true

        var rawEntries: [ArchiveRawEntry] = []
        rawEntries.reserveCapacity(min(limits.maxEntries, 256))
        var fileHeaderIndexByPath: [String: Int] = [:]

        var filteredNoiseCount = 0
        var stoppedByEntryLimit = false
        var stoppedByScanBudget = false
        var headerEncrypted = false
        var detectedFormat = ""
        var detectedFilter = ""

        let maxRawHeaders = max(limits.maxEntries * 8, limits.maxEntries + 4_000)
        var rawHeaderCount = 0
        var drainBuf: [UInt8] = []

        while rawHeaderCount < maxRawHeaders {
            if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
                ctx.stoppedByBudget = true
                stoppedByScanBudget = true
                break
            }

            var entryPtr: OpaquePointer?
            let rc = lib.readNextHeader(archive, &entryPtr)

            if rc == LibArchiveLibrary.archiveEOF {
                break
            }

            if rc != LibArchiveLibrary.archiveOK && rc != LibArchiveLibrary.archiveWarn {
                if ctx.stoppedByBudget {
                    stoppedByScanBudget = true
                    break
                }
                let err = currentErrorString(lib, archive)
                if rawEntries.isEmpty && (isEncryptionError(err) || lib.hasEncryptedEntries(archive) > 0) {
                    headerEncrypted = true
                    break
                }
                if !rawEntries.isEmpty {
                    // Partial entries already recovered before error/EOF
                    break
                }
                throw ArchiveReadError.corruptedArchive(err)
            }

            guard let entry = entryPtr else { continue }
            rawHeaderCount += 1

            if detectedFormat.isEmpty {
                detectedFormat = lib.formatName(archive).map { String(cString: $0) } ?? ""
                detectedFilter = lib.filterName(archive, 0).map { String(cString: $0) } ?? "none"

                if detectedFormat == "raw" {
                    if detectedFilter.isEmpty || detectedFilter == "none" {
                        throw ArchiveReadError.unrecognizedFormat
                    }
                    return try handleSingleCompressedStream(
                        lib: lib,
                        archive: archive,
                        entry: entry,
                        ctx: ctx,
                        fileName: fileName,
                        filterName: detectedFilter,
                        totalArchiveSize: fileSize,
                        config: config,
                        limits: limits
                    )
                }
            }

            let path = decodeEntryPathname(lib: lib, entry: entry, maxBytes: limits.maxPathBytes)
            let (components, hasTrailingSlash) = ArchiveTreeBuilder.normalizePath(path)
            if components.isEmpty {
                if isFilteredStreamingFormat(filter: detectedFilter) {
                    let drainResult = drainCurrentEntry(
                        lib: lib,
                        archive: archive,
                        entry: entry,
                        ctx: ctx,
                        buffer: &drainBuf
                    )
                    if drainResult == .budgetExceeded {
                        stoppedByScanBudget = true
                        break
                    }
                    if drainResult == .readError {
                        if !rawEntries.isEmpty { break }
                        throw ArchiveReadError.corruptedArchive(currentErrorString(lib, archive))
                    }
                }
                continue
            }
            if ArchiveTreeBuilder.isFinderNoise(components: components) {
                filteredNoiseCount += 1
                if isFilteredStreamingFormat(filter: detectedFilter) {
                    let drainResult = drainCurrentEntry(
                        lib: lib,
                        archive: archive,
                        entry: entry,
                        ctx: ctx,
                        buffer: &drainBuf
                    )
                    if drainResult == .budgetExceeded {
                        stoppedByScanBudget = true
                        break
                    }
                    if drainResult == .readError {
                        if !rawEntries.isEmpty { break }
                        throw ArchiveReadError.corruptedArchive(currentErrorString(lib, archive))
                    }
                }
                continue
            }

            if rawEntries.count >= limits.maxEntries {
                stoppedByEntryLimit = true
                break
            }

            let mode = lib.entryFiletype(entry) & S_IFMT
            let kind: ArchiveEntryKind
            if mode == S_IFDIR || hasTrailingSlash {
                kind = .directory
            } else if mode == S_IFLNK {
                let target = decodeEntrySymlink(lib: lib, entry: entry, maxBytes: limits.maxPathBytes)
                kind = .symlink(target: target)
            } else {
                kind = .file
            }

            let size: UInt64?
            if case .directory = kind {
                size = nil
            } else if lib.entrySizeIsSet(entry) != 0 {
                let rawSize = lib.entrySize(entry)
                size = rawSize >= 0 ? UInt64(rawSize) : nil
            } else {
                size = nil
            }

            let encrypted =
                lib.entryIsEncrypted(entry) != 0 ||
                lib.entryIsDataEncrypted(entry) != 0 ||
                lib.entryIsMetadataEncrypted(entry) != 0

            if case .file = kind {
                fileHeaderIndexByPath[components.joined(separator: "/")] = rawHeaderCount
            }

            rawEntries.append(
                ArchiveRawEntry(
                    path: path,
                    kind: kind,
                    size: size,
                    isEncrypted: encrypted
                )
            )

            if isFilteredStreamingFormat(filter: detectedFilter) {
                let drainResult = drainCurrentEntry(
                    lib: lib,
                    archive: archive,
                    entry: entry,
                    ctx: ctx,
                    buffer: &drainBuf
                )
                if drainResult == .budgetExceeded {
                    stoppedByScanBudget = true
                    break
                }
                if drainResult == .readError {
                    break
                }
            }
        }

        if headerEncrypted {
            return .archive(makeHeaderEncryptedData(fileName: fileName, totalSize: fileSize, bytesScanned: ctx.scanBytesRead))
        }

        let built = ArchiveTreeBuilder.buildTree(from: rawEntries, limits: limits)

        // Single-effective-file direct preview: when an unencrypted archive (after filtering Finder noise)
        // contains exactly one .jsonl / .csv / .tsv file (at root or inside single wrapper folder(s)),
        // stream-extract only its head and render directly instead of forcing an extra tree step.
        if !stoppedByEntryLimit,
           !stoppedByScanBudget,
           !built.stoppedByNodeLimit,
           !built.truncatedDepth,
           built.fileCount == 1,
           built.encryptedFileCount == 0,
           let single = findSingleUnwrappedFile(in: built.nodes),
           let targetKind = inlineTargetKind(for: single.node.name),
           let targetHeaderIndex = fileHeaderIndexByPath[single.normalizedPath] {
            if let direct = extractSingleEntryPreview(
                lib: lib,
                fd: fd,
                fileSize: fileSize,
                targetHeaderIndex: targetHeaderIndex,
                entryPath: single.normalizedPath,
                entrySize: single.node.size,
                targetKind: targetKind,
                archiveFileName: fileName,
                config: config,
                limits: limits,
                remainingDecompressedBytes: ctx.remainingDecompressedBytes,
                deadlineNs: ctx.deadlineNs
            ) {
                return direct
            }
        }

        return .archive(
            ArchivePreviewData(
                fileName: fileName,
                formatName: friendlyFormatLabel(format: detectedFormat, filter: detectedFilter),
                totalArchiveSize: fileSize,
                nodes: built.nodes,
                fileCount: built.fileCount,
                folderCount: built.folderCount,
                encryptedFileCount: built.encryptedFileCount,
                allEntriesEncrypted: built.allEntriesEncrypted,
                isHeaderEncrypted: false,
                filteredNoiseCount: filteredNoiseCount,
                stoppedByEntryLimit: stoppedByEntryLimit,
                stoppedByScanBudget: stoppedByScanBudget,
                bytesScanned: ctx.scanBytesRead > 0 ? ctx.scanBytesRead : ctx.probeBytesRead,
                singleStreamFilter: nil,
                stoppedByNodeLimit: built.stoppedByNodeLimit,
                truncatedDepth: built.truncatedDepth
            )
        )
    }

    // MARK: - Single-File Inline Extraction (.jsonl.zip / .csv.zip / .jsonl.gz / .csv.gz)

    private enum InlineTargetKind {
        case jsonl
        case csv(isTSV: Bool)
    }

    private static func inlineTargetKind(for fileName: String) -> InlineTargetKind? {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".jsonl") {
            return .jsonl
        }
        if lower.hasSuffix(".csv") {
            return .csv(isTSV: false)
        }
        if lower.hasSuffix(".tsv") {
            return .csv(isTSV: true)
        }
        return nil
    }

    private static func findSingleUnwrappedFile(
        in nodes: [ArchiveTreeNode]
    ) -> (normalizedPath: String, node: ArchiveTreeNode)? {
        var current = nodes
        var parts: [String] = []
        while current.count == 1, current[0].isDirectory {
            parts.append(current[0].name)
            current = current[0].children
        }
        guard current.count == 1 else { return nil }
        let leaf = current[0]
        guard case .file = leaf.kind, !leaf.isEncrypted else { return nil }
        parts.append(leaf.name)
        return (parts.joined(separator: "/"), leaf)
    }

    private static func extractSingleEntryPreview(
        lib: LibArchiveLibrary,
        fd: Int32,
        fileSize: UInt64,
        targetHeaderIndex: Int,
        entryPath: String,
        entrySize: UInt64?,
        targetKind: InlineTargetKind,
        archiveFileName: String,
        config: EffectivePreviewConfig,
        limits: ArchiveScanLimits,
        remainingDecompressedBytes: Int64,
        deadlineNs: UInt64
    ) -> ArchivePreviewContent? {
        guard Darwin.lseek(fd, 0, SEEK_SET) == 0 else { return nil }
        guard let archive = lib.readNew() else { return nil }
        defer { _ = lib.readFree(archive) }

        _ = lib.supportFormatZip(archive)
        _ = lib.supportFormat7zip(archive)
        _ = lib.supportFormatTar(archive)
        _ = lib.supportFormatEmpty(archive)
        _ = lib.supportFormatRaw(archive)

        _ = lib.supportFilterGzip(archive)
        _ = lib.supportFilterBzip2(archive)
        _ = lib.supportFilterXZ(archive)
        _ = lib.supportFilterLZMA(archive)
        _ = lib.supportFilterCompress(archive)
        _ = lib.setOptions(archive, "zip:!mac-ext")

        let ctx = BoundedReadContext(
            fd: fd,
            fileSize: Int64(fileSize),
            maxScanBytes: limits.maxScanBytes,
            maxDecompressedScanBytes: remainingDecompressedBytes,
            maxDurationSeconds: limits.maxScanDurationSeconds,
            deadlineNs: deadlineNs
        )

        return withExtendedLifetime(ctx) {
            _ = lib.setReadCallback(archive, boundedReadCallback)
            _ = lib.setSeekCallback(archive, boundedSeekCallback)
            _ = lib.setSkipCallback(archive, boundedSkipCallback)
            _ = lib.setCallbackData(archive, Unmanaged.passUnretained(ctx).toOpaque())

            let openRC = lib.readOpen1(archive)
            guard openRC == LibArchiveLibrary.archiveOK || openRC == LibArchiveLibrary.archiveWarn else {
                return nil
            }
            ctx.enforceBudget = true

            var detectedFilter = ""
            var drainBuf: [UInt8] = []
            var currentHeaderIndex = 0
            while currentHeaderIndex < targetHeaderIndex {
                if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
                    ctx.stoppedByBudget = true
                    return nil
                }
                var entryPtr: OpaquePointer?
                let rc = lib.readNextHeader(archive, &entryPtr)
                guard rc == LibArchiveLibrary.archiveOK || rc == LibArchiveLibrary.archiveWarn,
                      let entry = entryPtr else {
                    return nil
                }
                currentHeaderIndex += 1

                if detectedFilter.isEmpty {
                    detectedFilter = lib.filterName(archive, 0).map { String(cString: $0) } ?? "none"
                }

                if currentHeaderIndex < targetHeaderIndex,
                   isFilteredStreamingFormat(filter: detectedFilter) {
                    if drainCurrentEntry(
                        lib: lib,
                        archive: archive,
                        entry: entry,
                        ctx: ctx,
                        buffer: &drainBuf
                    ) != .completed {
                        return nil
                    }
                }
            }

            let sourceDesc = "From archive: \(entryPath)"
            let displaySize = entrySize ?? fileSize
            let sizeLabel = entrySize != nil ? "uncompressed" : "archive"

            return readInlinePreviewFromCurrentEntry(
                lib: lib,
                archive: archive,
                ctx: ctx,
                targetKind: targetKind,
                fileName: archiveFileName,
                streamTotalSize: displaySize,
                displayTotalSize: displaySize,
                totalSizeLabel: sizeLabel,
                sourceDescription: sourceDesc,
                config: config,
                fallbackToNilOnReadError: true
            )
        }
    }

    private static func readInlinePreviewFromCurrentEntry(
        lib: LibArchiveLibrary,
        archive: OpaquePointer,
        ctx: BoundedReadContext,
        targetKind: InlineTargetKind,
        fileName: String,
        streamTotalSize: UInt64,
        displayTotalSize: UInt64,
        totalSizeLabel: String,
        sourceDescription: String,
        config: EffectivePreviewConfig,
        fallbackToNilOnReadError: Bool
    ) -> ArchivePreviewContent? {
        var readBuf = [UInt8](repeating: 0, count: 32_768)
        var hadReadError = false
        var decodedAnyBytes = false

        let readChunk: (Int) throws -> Data = { maxCount in
            guard maxCount > 0 else { return Data() }
            if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
                ctx.stoppedByBudget = true
                return Data()
            }
            let toRead = min(maxCount, readBuf.count)
            let n = readBuf.withUnsafeMutableBytes { rawBuf in
                lib.readData(archive, rawBuf.baseAddress, toRead)
            }
            if n < 0 {
                hadReadError = true
                return Data()
            }
            if n == 0 {
                return Data()
            }
            decodedAnyBytes = true
            return Data(readBuf[0..<n])
        }

        switch targetKind {
        case .jsonl:
            guard let head = try? StreamReader.readHeadLines(
                totalFileSize: streamTotalSize,
                maxLines: config.maxLines,
                maxTotalBytes: config.maxSizeBytes,
                maxLineBytes: config.maxLineBytes,
                readChunk: readChunk
            ) else {
                return nil
            }
            if fallbackToNilOnReadError && (hadReadError || ctx.stoppedByBudget) && !decodedAnyBytes {
                return nil
            }
            let formatted = JSONLFormatter.format(
                head: head,
                fileName: fileName,
                config: config,
                sourceDescription: sourceDescription,
                displayTotalSize: displayTotalSize,
                totalSizeLabel: totalSizeLabel
            )
            return .jsonl(formatted)

        case .csv(let isTSV):
            guard let head = try? StreamReader.readHeadBytes(
                totalFileSize: streamTotalSize,
                maxBytes: config.maxSizeBytes,
                readChunk: readChunk
            ) else {
                return nil
            }
            if fallbackToNilOnReadError && (hadReadError || ctx.stoppedByBudget) && !decodedAnyBytes {
                return nil
            }
            let parsed = CSVParser.parse(
                head: head,
                fileName: fileName,
                isTSV: isTSV,
                config: config,
                sourceDescription: sourceDescription,
                displayTotalSize: displayTotalSize,
                totalSizeLabelPrefix: totalSizeLabel
            )
            return .csv(parsed)
        }
    }

    private static func handleSingleCompressedStream(
        lib: LibArchiveLibrary,
        archive: OpaquePointer,
        entry: OpaquePointer,
        ctx: BoundedReadContext,
        fileName: String,
        filterName: String,
        totalArchiveSize: UInt64,
        config: EffectivePreviewConfig,
        limits: ArchiveScanLimits
    ) throws -> ArchivePreviewContent {
        let strippedName = stripCompressionExtension(from: fileName)
        let headerRawName = decodeEntryPathname(lib: lib, entry: entry, maxBytes: limits.maxPathBytes)
        let headerName = ArchiveTreeBuilder.normalizePath(headerRawName).components.last

        let innerName: String
        if inlineTargetKind(for: strippedName) != nil {
            innerName = strippedName
        } else if let headerName, !headerName.isEmpty, headerName != "data" {
            innerName = headerName
        } else if !strippedName.isEmpty {
            innerName = strippedName
        } else {
            innerName = fileName
        }

        if let targetKind = inlineTargetKind(for: innerName),
           let direct = readInlinePreviewFromCurrentEntry(
               lib: lib,
               archive: archive,
               ctx: ctx,
               targetKind: targetKind,
               fileName: fileName,
               streamTotalSize: totalArchiveSize,
               displayTotalSize: totalArchiveSize,
               totalSizeLabel: "compressed",
               sourceDescription: "From \(filterName) stream",
               config: config,
               fallbackToNilOnReadError: false
           ) {
            return direct
        }

        let singleNode = ArchiveTreeNode(
            name: innerName,
            kind: .file,
            size: nil,
            isEncrypted: false,
            children: []
        )

        return .archive(
            ArchivePreviewData(
                fileName: fileName,
                formatName: filterName.uppercased(),
                totalArchiveSize: totalArchiveSize,
                nodes: [singleNode],
                fileCount: 1,
                folderCount: 0,
                encryptedFileCount: 0,
                allEntriesEncrypted: false,
                isHeaderEncrypted: false,
                filteredNoiseCount: 0,
                stoppedByEntryLimit: false,
                stoppedByScanBudget: false,
                bytesScanned: ctx.scanBytesRead > 0 ? ctx.scanBytesRead : ctx.probeBytesRead,
                singleStreamFilter: filterName
            )
        )
    }

    // MARK: - Helpers

    private enum DrainResult {
        case completed
        case budgetExceeded
        case readError
    }

    private static func isFilteredStreamingFormat(filter: String) -> Bool {
        !filter.isEmpty && filter != "none"
    }

    private static func drainCurrentEntry(
        lib: LibArchiveLibrary,
        archive: OpaquePointer,
        entry: OpaquePointer,
        ctx: BoundedReadContext,
        buffer: inout [UInt8]
    ) -> DrainResult {
        if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
            ctx.stoppedByBudget = true
            return .budgetExceeded
        }

        if lib.entrySizeIsSet(entry) != 0 {
            let declaredSize = lib.entrySize(entry)
            if declaredSize > 0 && declaredSize > ctx.remainingDecompressedBytes {
                ctx.stoppedByBudget = true
                return .budgetExceeded
            }
            if declaredSize == 0 {
                return .completed
            }
        }

        if buffer.isEmpty {
            buffer = [UInt8](repeating: 0, count: 32_768)
        }

        while true {
            if ctx.stoppedByBudget || ctx.isDeadlineExceeded {
                ctx.stoppedByBudget = true
                return .budgetExceeded
            }
            let remaining = ctx.remainingDecompressedBytes
            if remaining <= 0 {
                // Probe 1 byte to distinguish exact-budget EOF from an entry exceeding the budget.
                let n = buffer.withUnsafeMutableBytes { rawBuf in
                    lib.readData(archive, rawBuf.baseAddress, 1)
                }
                if n == 0 {
                    return ctx.stoppedByBudget ? .budgetExceeded : .completed
                }
                if n < 0 {
                    return ctx.stoppedByBudget ? .budgetExceeded : .readError
                }
                ctx.decompressedBytesRead += Int64(n)
                ctx.stoppedByBudget = true
                return .budgetExceeded
            }
            let toRead = Int(min(Int64(buffer.count), remaining))
            let n = buffer.withUnsafeMutableBytes { rawBuf in
                lib.readData(archive, rawBuf.baseAddress, toRead)
            }
            if n == 0 {
                return ctx.stoppedByBudget ? .budgetExceeded : .completed
            }
            if n < 0 {
                return ctx.stoppedByBudget ? .budgetExceeded : .readError
            }
            ctx.decompressedBytesRead += Int64(n)
        }
    }

    private static func decodeEntryPathname(
        lib: LibArchiveLibrary,
        entry: OpaquePointer,
        maxBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes
    ) -> String {
        if let utf8Ptr = lib.entryPathnameUTF8(entry),
           let s = ArchivePathDecoder.decodeUTF8CString(utf8Ptr, maxBytes: maxBytes),
           !s.isEmpty {
            return s
        }
        return ArchivePathDecoder.decodeCString(lib.entryPathname(entry), maxBytes: maxBytes) ?? ""
    }

    private static func decodeEntrySymlink(
        lib: LibArchiveLibrary,
        entry: OpaquePointer,
        maxBytes: Int = SpaceViewerConstants.defaultArchiveMaxPathBytes
    ) -> String? {
        if let utf8Ptr = lib.entrySymlinkUTF8(entry),
           let s = ArchivePathDecoder.decodeUTF8CString(utf8Ptr, maxBytes: maxBytes),
           !s.isEmpty {
            return s
        }
        if let decoded = ArchivePathDecoder.decodeCString(lib.entrySymlink(entry), maxBytes: maxBytes), !decoded.isEmpty {
            return decoded
        }
        return nil
    }

    private static func currentErrorString(_ lib: LibArchiveLibrary, _ archive: OpaquePointer) -> String {
        lib.errorString(archive).map { String(cString: $0) } ?? ""
    }

    private static func isEncryptionError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("encrypt") || lower.contains("passphrase") || lower.contains("password")
    }

    private static func makeHeaderEncryptedData(
        fileName: String,
        totalSize: UInt64,
        bytesScanned: Int64
    ) -> ArchivePreviewData {
        ArchivePreviewData(
            fileName: fileName,
            formatName: "",
            totalArchiveSize: totalSize,
            nodes: [],
            fileCount: 0,
            folderCount: 0,
            encryptedFileCount: 0,
            allEntriesEncrypted: true,
            isHeaderEncrypted: true,
            filteredNoiseCount: 0,
            stoppedByEntryLimit: false,
            stoppedByScanBudget: false,
            bytesScanned: bytesScanned,
            singleStreamFilter: nil
        )
    }

    private static func stripCompressionExtension(from fileName: String) -> String {
        let suffixes = [".gz", ".gzip", ".bz2", ".bzip2", ".xz", ".lzma", ".z"]
        let lower = fileName.lowercased()
        for suffix in suffixes where lower.hasSuffix(suffix) && fileName.count > suffix.count {
            return String(fileName.dropLast(suffix.count))
        }
        return fileName
    }

    private static func friendlyFormatLabel(format: String, filter: String) -> String {
        let lowerFmt = format.lowercased()
        let lowerFlt = filter.lowercased()
        if lowerFmt.contains("zip") {
            return lowerFmt.contains("7-zip") || lowerFmt.contains("7zip") ? "7-Zip" : "ZIP"
        }
        if lowerFmt.contains("tar") || lowerFmt.contains("pax") || lowerFmt.contains("ustar") {
            switch lowerFlt {
            case "gzip": return "TAR.GZ"
            case "bzip2": return "TAR.BZ2"
            case "xz": return "TAR.XZ"
            case "lzma": return "TAR.LZMA"
            default: return "TAR"
            }
        }
        return format
    }
}
