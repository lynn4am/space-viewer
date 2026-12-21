import AppKit
import SpaceViewerCore
import SwiftUI

public struct SpaceViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    public init() {}

    public var body: some Scene {
        Window("SpaceViewer", id: "main") {
            SettingsView()
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        ConfigStore.ensureDefaultConfigExists()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@MainActor
public final class SettingsViewModel: ObservableObject {
    @Published public var config: SpaceViewerConfig
    @Published public var isJSONLEnabled: Bool = false
    @Published public var isMarkdownEnabled: Bool = false
    @Published public var isArchiveEnabled: Bool = false
    @Published public private(set) var isLoadingInitialStates: Bool = true
    @Published public private(set) var updatingExtensions: Set<PreviewExtension> = []
    @Published public var statusMessage: String = "修改自动生效 · 不更改默认打开方式"
    @Published public var statusIsError: Bool = false

    private var suppressAutoSave = false
    private let configURL: URL?
    private let queryStateHandler: @Sendable (PreviewExtension) async -> PluginElectionState
    private let setEnabledHandler: @Sendable (Bool, PreviewExtension) async -> Result<PluginElectionState, Error>

    public init(
        configURL: URL? = nil,
        queryState: @escaping @Sendable (PreviewExtension) async -> PluginElectionState = { await PluginManager.queryState(for: $0) },
        setEnabled: @escaping @Sendable (Bool, PreviewExtension) async -> Result<PluginElectionState, Error> = { await PluginManager.setEnabled($0, for: $1) }
    ) {
        ConfigStore.ensureDefaultConfigExists(at: configURL)
        self.config = ConfigStore.load(from: configURL)
        self.configURL = configURL
        self.queryStateHandler = queryState
        self.setEnabledHandler = setEnabled
    }

    public func isToggleDisabled(for ext: PreviewExtension) -> Bool {
        isLoadingInitialStates || updatingExtensions.contains(ext)
    }

    public func loadInitialStates() async {
        isLoadingInitialStates = true
        let queryState = queryStateHandler
        let states = await withTaskGroup(
            of: (PreviewExtension, PluginElectionState).self,
            returning: [PreviewExtension: PluginElectionState].self
        ) { group in
            for ext in PreviewExtension.allCases {
                group.addTask {
                    let state = await queryState(ext)
                    return (ext, state)
                }
            }
            var collected: [PreviewExtension: PluginElectionState] = [:]
            for await (ext, state) in group {
                collected[ext] = state
            }
            return collected
        }

        for (ext, state) in states {
            applyState(state.isEffectivelyEnabled, for: ext)
        }
        isLoadingInitialStates = false
    }

    @discardableResult
    public func setExtensionEnabled(_ enabled: Bool, for ext: PreviewExtension) -> Task<Void, Never>? {
        guard !isLoadingInitialStates, !updatingExtensions.contains(ext) else {
            return nil
        }

        updatingExtensions.insert(ext)
        applyState(enabled, for: ext)

        let setEnabled = setEnabledHandler
        let queryState = queryStateHandler

        return Task {
            defer {
                updatingExtensions.remove(ext)
            }
            let result = await setEnabled(enabled, ext)
            switch result {
            case .success(let state):
                let effective = state.isEffectivelyEnabled
                applyState(effective, for: ext)
                statusIsError = false
                statusMessage = effective
                    ? "已开启 \(ext.formatLabel) 空格预览"
                    : "已关闭 \(ext.formatLabel) 空格预览"
            case .failure(let error):
                let liveState = await queryState(ext)
                applyState(liveState.isEffectivelyEnabled, for: ext)
                statusIsError = true
                statusMessage = "切换失败：\(error.localizedDescription)"
            }
        }
    }

    private func applyState(_ enabled: Bool, for ext: PreviewExtension) {
        switch ext {
        case .jsonl:
            isJSONLEnabled = enabled
        case .markdown:
            isMarkdownEnabled = enabled
        case .archive:
            isArchiveEnabled = enabled
        }
    }

    public func saveConfig() {
        guard !suppressAutoSave else { return }
        var normalized = config
        normalized.maxLines = min(
            max(normalized.maxLines, SpaceViewerConfig.maxLinesRange.lowerBound),
            SpaceViewerConfig.maxLinesRange.upperBound
        )
        normalized.maxSizeKB = min(
            max(normalized.maxSizeKB, SpaceViewerConfig.maxSizeKBRange.lowerBound),
            SpaceViewerConfig.maxSizeKBRange.upperBound
        )
        do {
            try ConfigStore.save(normalized, to: configURL)
            statusIsError = false
            statusMessage = "已保存 · 下次按空格生效"
        } catch {
            statusIsError = true
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    public func resetDefaults() {
        suppressAutoSave = true
        config = .default
        suppressAutoSave = false
        saveConfig()
        statusIsError = false
        statusMessage = "已恢复默认配置"
    }
}

struct SettingsView: View {
    @StateObject private var vm = SettingsViewModel()

    private static var maxLinesRangeHint: String {
        "有效范围 \(SpaceViewerConfig.maxLinesRange.lowerBound.formatted()) 至 \(SpaceViewerConfig.maxLinesRange.upperBound.formatted()) 行"
    }

    private static var maxSizeKBRangeHint: String {
        "有效范围 \(SpaceViewerConfig.maxSizeKBRange.lowerBound.formatted()) 至 \(SpaceViewerConfig.maxSizeKBRange.upperBound.formatted()) KB"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SpaceViewer")
                        .font(.headline)
                    Text("JSONL · Markdown · 压缩包快速查看插件")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { vm.isJSONLEnabled },
                        set: { _ = vm.setExtensionEnabled($0, for: .jsonl) }
                    )) {
                        Text("启用 .jsonl 预览")
                    }
                    .toggleStyle(.switch)
                    .disabled(vm.isToggleDisabled(for: .jsonl))

                    Toggle(isOn: Binding(
                        get: { vm.isMarkdownEnabled },
                        set: { _ = vm.setExtensionEnabled($0, for: .markdown) }
                    )) {
                        Text("启用 .md 预览")
                    }
                    .toggleStyle(.switch)
                    .disabled(vm.isToggleDisabled(for: .markdown))

                    Toggle(isOn: Binding(
                        get: { vm.isArchiveEnabled },
                        set: { _ = vm.setExtensionEnabled($0, for: .archive) }
                    )) {
                        Text("启用 .zip / .7z / .tar 预览")
                    }
                    .toggleStyle(.switch)
                    .disabled(vm.isToggleDisabled(for: .archive))
                }

                Section {
                    HStack {
                        Text("最大预览行数")
                        Spacer()
                        TextField("", value: $vm.config.maxLines, format: .number, prompt: Text(""))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("最大预览行数（行）")
                            .accessibilityHint(Self.maxLinesRangeHint)
                        Text("行")
                            .foregroundColor(.secondary)
                            .frame(width: 24, alignment: .leading)
                            .accessibilityHidden(true)
                    }

                    HStack {
                        Text("最大读取大小")
                        Spacer()
                        TextField("", value: $vm.config.maxSizeKB, format: .number, prompt: Text(""))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("最大读取大小（KB）")
                            .accessibilityHint(Self.maxSizeKBRangeHint)
                        Text("KB")
                            .foregroundColor(.secondary)
                            .frame(width: 24, alignment: .leading)
                            .accessibilityHidden(true)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            Divider()

            HStack {
                Text(vm.statusMessage)
                    .font(.caption)
                    .foregroundColor(vm.statusIsError ? .red : .secondary)
                    .lineLimit(1)
                Spacer()
                Button("恢复默认") {
                    vm.resetDefaults()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 390, height: 378)
        .task {
            await vm.loadInitialStates()
        }
        .onChange(of: vm.config) { _ in
            vm.saveConfig()
        }
    }
}
