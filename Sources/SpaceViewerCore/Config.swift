import Foundation
import Darwin

public enum SpaceViewerConstants {
    public static let appBundleID = "com.spaceviewer.app"
    public static let jsonlExtensionBundleID = "com.spaceviewer.app.jsonl-preview"
    public static let markdownExtensionBundleID = "com.spaceviewer.app.markdown-preview"
    public static let archiveExtensionBundleID = "com.spaceviewer.app.archive-preview"
    public static let jsonlUTI = "com.spaceviewer.jsonl"
    public static let configDirName = "space-viewer"
    public static let configFileName = "config.json"

    public static let defaultIndent = 4
    public static let defaultMaxLineBytes = 131_072
    public static let defaultFontSize = 13

    public static let defaultArchiveMaxEntries = 1_000
    public static let defaultArchiveMaxScanBytes: Int64 = 16 * 1024 * 1024
    public static let defaultArchiveMaxDecompressedScanBytes: Int64 = 64 * 1024 * 1024
    public static let defaultArchiveMaxScanDurationSeconds: Double = 0.8
    public static let defaultArchiveMaxPathBytes = 4_096
    public static let defaultArchiveMaxDepth = 64
    public static let defaultArchiveMaxTreeNodes = 4_000
    public static let defaultArchiveMaxHTMLBytes = 4 * 1024 * 1024

    public static let defaultCSVMaxColumns = 50
    public static let defaultCSVMaxCellChars = 200
}

public struct EffectivePreviewConfig: Sendable, Equatable {
    public let maxLines: Int
    public let maxSizeBytes: Int
    public let maxSizeKB: Int
    public let indent: Int
    public let maxLineBytes: Int
    public let fontSize: Int

    public init(
        maxLines: Int,
        maxSizeBytes: Int,
        maxSizeKB: Int,
        indent: Int = SpaceViewerConstants.defaultIndent,
        maxLineBytes: Int = SpaceViewerConstants.defaultMaxLineBytes,
        fontSize: Int = SpaceViewerConstants.defaultFontSize
    ) {
        self.maxLines = maxLines
        self.maxSizeBytes = maxSizeBytes
        self.maxSizeKB = maxSizeKB
        self.indent = indent
        self.maxLineBytes = maxLineBytes
        self.fontSize = fontSize
    }
}

public struct SpaceViewerConfig: Codable, Sendable, Equatable {
    public var maxLines: Int
    public var maxSizeKB: Int

    public static let maxLinesRange: ClosedRange<Int> = 1...10_000
    public static let maxSizeKBRange: ClosedRange<Int> = 4...16_384

    public static let `default` = SpaceViewerConfig(
        maxLines: 100,
        maxSizeKB: 512
    )

    public init(
        maxLines: Int = 100,
        maxSizeKB: Int = 512
    ) {
        self.maxLines = maxLines
        self.maxSizeKB = maxSizeKB
    }

    enum CodingKeys: String, CodingKey {
        case maxLines = "max_lines"
        case maxSizeKB = "max_size_kb"
        case maxSize = "max_size"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.maxLines = try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? Self.default.maxLines
        if let kb = try c.decodeIfPresent(Int.self, forKey: .maxSizeKB) {
            self.maxSizeKB = kb
        } else if let sizeValue = Self.decodeFlexibleSizeKB(container: c, key: .maxSize) {
            self.maxSizeKB = sizeValue
        } else {
            self.maxSizeKB = Self.default.maxSizeKB
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(maxLines, forKey: .maxLines)
        try c.encode(maxSizeKB, forKey: .maxSizeKB)
    }

    public func effective() -> EffectivePreviewConfig {
        let lines = min(max(maxLines, Self.maxLinesRange.lowerBound), Self.maxLinesRange.upperBound)
        let sizeKB = min(max(maxSizeKB, Self.maxSizeKBRange.lowerBound), Self.maxSizeKBRange.upperBound)
        return EffectivePreviewConfig(
            maxLines: lines,
            maxSizeBytes: sizeKB * 1024,
            maxSizeKB: sizeKB,
            indent: SpaceViewerConstants.defaultIndent,
            maxLineBytes: SpaceViewerConstants.defaultMaxLineBytes,
            fontSize: SpaceViewerConstants.defaultFontSize
        )
    }

    /// Supports hand-edited `"max_size"` as integer bytes (e.g. 524288) or strings ("256KB", "1MB").
    static func decodeFlexibleSizeKB<K: CodingKey>(
        container: KeyedDecodingContainer<K>,
        key: K
    ) -> Int? {
        if let rawBytes = try? container.decodeIfPresent(Int.self, forKey: key) {
            return max(1, (rawBytes + 1023) / 1024)
        }
        if let rawStr = try? container.decodeIfPresent(String.self, forKey: key) {
            let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if trimmed.hasSuffix("MB"), let val = Double(trimmed.dropLast(2).trimmingCharacters(in: .whitespaces)) {
                return max(1, Int((val * 1024.0).rounded()))
            }
            if trimmed.hasSuffix("KB"), let val = Double(trimmed.dropLast(2).trimmingCharacters(in: .whitespaces)) {
                return max(1, Int(val.rounded()))
            }
            if trimmed.hasSuffix("K"), let val = Double(trimmed.dropLast(1).trimmingCharacters(in: .whitespaces)) {
                return max(1, Int(val.rounded()))
            }
            if trimmed.hasSuffix("M"), let val = Double(trimmed.dropLast(1).trimmingCharacters(in: .whitespaces)) {
                return max(1, Int((val * 1024.0).rounded()))
            }
            if trimmed.hasSuffix("B"), let val = Double(trimmed.dropLast(1).trimmingCharacters(in: .whitespaces)) {
                return max(1, Int((val / 1024.0).rounded(.up)))
            }
            if let rawBytes = Double(trimmed) {
                return max(1, Int((rawBytes / 1024.0).rounded(.up)))
            }
        }
        return nil
    }
}

public enum ConfigStore {
    /// Returns the real user home directory even when running inside an App Sandbox container.
    public static func realHomeDirectory() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }

    public static var configDirectoryURL: URL {
        URL(fileURLWithPath: realHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(SpaceViewerConstants.configDirName, isDirectory: true)
    }

    public static var configFileURL: URL {
        configDirectoryURL.appendingPathComponent(SpaceViewerConstants.configFileName, isDirectory: false)
    }

    public static func load(from url: URL? = nil) -> SpaceViewerConfig {
        let target = url ?? configFileURL
        guard let data = try? Data(contentsOf: target) else {
            return .default
        }
        if let decoded = try? JSONDecoder().decode(SpaceViewerConfig.self, from: data) {
            return decoded
        }
        return .default
    }

    public static func save(_ config: SpaceViewerConfig, to url: URL? = nil) throws {
        let target = url ?? configFileURL
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(config)
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    public static func ensureDefaultConfigExists(at url: URL? = nil) {
        let target = url ?? configFileURL
        if !FileManager.default.fileExists(atPath: target.path) {
            try? save(.default, to: target)
        }
    }
}
