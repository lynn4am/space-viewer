import Foundation
import SpaceViewerCore

enum PreviewExtension: CaseIterable {
    case jsonl
    case markdown
    case archive

    var bundleID: String {
        switch self {
        case .jsonl:
            return SpaceViewerConstants.jsonlExtensionBundleID
        case .markdown:
            return SpaceViewerConstants.markdownExtensionBundleID
        case .archive:
            return SpaceViewerConstants.archiveExtensionBundleID
        }
    }

    var embeddedRelativePath: String {
        switch self {
        case .jsonl:
            return "Contents/PlugIns/JSONLPreview.appex"
        case .markdown:
            return "Contents/PlugIns/MarkdownPreview.appex"
        case .archive:
            return "Contents/PlugIns/ArchivePreview.appex"
        }
    }

    var formatLabel: String {
        switch self {
        case .jsonl:
            return ".jsonl"
        case .markdown:
            return ".md"
        case .archive:
            return "压缩包"
        }
    }
}

enum PluginElectionState: Equatable {
    case enabled
    case disabled
    case undecided
    case notRegistered

    var isEffectivelyEnabled: Bool {
        self == .enabled
    }
}

enum PluginManager {
    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    static func queryState(for ext: PreviewExtension) -> PluginElectionState {
        let output = runCommand("/usr/bin/pluginkit", arguments: ["-m", "-v", "-i", ext.bundleID])
        for rawLine in output.stdout.components(separatedBy: .newlines) {
            guard rawLine.contains(ext.bundleID) else { continue }
            if rawLine.hasPrefix("+") {
                return .enabled
            } else if rawLine.hasPrefix("-") {
                return .disabled
            } else {
                return .undecided
            }
        }
        return .notRegistered
    }

    static func setEnabled(_ enabled: Bool, for ext: PreviewExtension) -> Result<PluginElectionState, Error> {
        let appURL = Bundle.main.bundleURL
        if appURL.pathExtension == "app" {
            _ = runCommand(lsregisterPath, arguments: ["-f", appURL.path])
            let extURL = appURL.appendingPathComponent(ext.embeddedRelativePath)
            if FileManager.default.fileExists(atPath: extURL.path) {
                _ = runCommand("/usr/bin/pluginkit", arguments: ["-a", extURL.path])
            }
        }

        let election = enabled ? "use" : "ignore"
        let res = runCommand("/usr/bin/pluginkit", arguments: ["-e", election, "-i", ext.bundleID])
        if res.exitCode != 0 {
            let message = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(NSError(
                domain: "SpaceViewer.PluginManager",
                code: Int(res.exitCode),
                userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "pluginkit 执行失败" : message]
            ))
        }

        _ = runCommand("/usr/bin/qlmanage", arguments: ["-r"])
        return .success(queryState(for: ext))
    }

    private struct CommandResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    @discardableResult
    private static func runCommand(_ executable: String, arguments: [String]) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
            process.waitUntilExit()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            return CommandResult(
                exitCode: process.terminationStatus,
                stdout: String(decoding: outData, as: UTF8.self),
                stderr: String(decoding: errData, as: UTF8.self)
            )
        } catch {
            return CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
    }
}
