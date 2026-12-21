import Foundation
import SpaceViewerCore

public enum PreviewExtension: CaseIterable, Hashable, Sendable {
    case jsonl
    case markdown
    case archive

    public var bundleID: String {
        switch self {
        case .jsonl:
            return SpaceViewerConstants.jsonlExtensionBundleID
        case .markdown:
            return SpaceViewerConstants.markdownExtensionBundleID
        case .archive:
            return SpaceViewerConstants.archiveExtensionBundleID
        }
    }

    public var embeddedRelativePath: String {
        switch self {
        case .jsonl:
            return "Contents/PlugIns/JSONLPreview.appex"
        case .markdown:
            return "Contents/PlugIns/MarkdownPreview.appex"
        case .archive:
            return "Contents/PlugIns/ArchivePreview.appex"
        }
    }

    public var formatLabel: String {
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

public enum PluginElectionState: Equatable, Sendable {
    case enabled
    case disabled
    case undecided
    case notRegistered

    public var isEffectivelyEnabled: Bool {
        self == .enabled
    }
}

public enum PluginManager {
    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    private static let processQueue = DispatchQueue(
        label: "com.spaceviewer.app.plugin-command",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public struct CommandResult: Sendable, Equatable {
        public let exitCode: Int32
        public let stdout: String
        public let stderr: String

        public init(exitCode: Int32, stdout: String, stderr: String) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    private final class CommandOutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stdoutData = Data()
        private var stderrData = Data()
        private var exitCode: Int32 = -1

        func setStdout(_ data: Data) {
            lock.lock()
            stdoutData = data
            lock.unlock()
        }

        func setStderr(_ data: Data) {
            lock.lock()
            stderrData = data
            lock.unlock()
        }

        func setExitCode(_ code: Int32) {
            lock.lock()
            exitCode = code
            lock.unlock()
        }

        func makeResult() -> CommandResult {
            lock.lock()
            let result = CommandResult(
                exitCode: exitCode,
                stdout: String(decoding: stdoutData, as: UTF8.self),
                stderr: String(decoding: stderrData, as: UTF8.self)
            )
            lock.unlock()
            return result
        }
    }

    public static func queryState(for ext: PreviewExtension) async -> PluginElectionState {
        let output = await runCommand("/usr/bin/pluginkit", arguments: ["-m", "-v", "-i", ext.bundleID])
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

    public static func setEnabled(_ enabled: Bool, for ext: PreviewExtension) async -> Result<PluginElectionState, Error> {
        let appURL = Bundle.main.bundleURL
        if appURL.pathExtension == "app" {
            _ = await runCommand(lsregisterPath, arguments: ["-f", appURL.path])
            let extURL = appURL.appendingPathComponent(ext.embeddedRelativePath)
            if FileManager.default.fileExists(atPath: extURL.path) {
                _ = await runCommand("/usr/bin/pluginkit", arguments: ["-a", extURL.path])
            }
        }

        let election = enabled ? "use" : "ignore"
        let res = await runCommand("/usr/bin/pluginkit", arguments: ["-e", election, "-i", ext.bundleID])
        if res.exitCode != 0 {
            let message = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(NSError(
                domain: "SpaceViewer.PluginManager",
                code: Int(res.exitCode),
                userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "pluginkit 执行失败" : message]
            ))
        }

        _ = await runCommand("/usr/bin/qlmanage", arguments: ["-r"])
        return .success(await queryState(for: ext))
    }

    @discardableResult
    public static func runCommand(_ executable: String, arguments: [String]) async -> CommandResult {
        await withCheckedContinuation { continuation in
            processQueue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let group = DispatchGroup()
                let box = CommandOutputBox()

                group.enter()
                process.terminationHandler = { terminatedProcess in
                    box.setExitCode(terminatedProcess.terminationStatus)
                    group.leave()
                }

                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    try? outPipe.fileHandleForReading.close()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForWriting.close()
                    group.leave()
                    continuation.resume(returning: CommandResult(
                        exitCode: -1,
                        stdout: "",
                        stderr: error.localizedDescription
                    ))
                    return
                }

                group.enter()
                processQueue.async {
                    let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? outPipe.fileHandleForReading.close()
                    box.setStdout(data)
                    group.leave()
                }

                group.enter()
                processQueue.async {
                    let data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? errPipe.fileHandleForReading.close()
                    box.setStderr(data)
                    group.leave()
                }

                group.notify(queue: processQueue) {
                    continuation.resume(returning: box.makeResult())
                }
            }
        }
    }
}
