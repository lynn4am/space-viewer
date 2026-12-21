import AppKit
import SpaceViewerCore
import SwiftUI

@main
struct SpaceViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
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
final class SettingsViewModel: ObservableObject {
    @Published var config: SpaceViewerConfig
    @Published var isJSONLEnabled: Bool
    @Published var isMarkdownEnabled: Bool
    @Published var isArchiveEnabled: Bool
    @Published var statusMessage: String = "修改自动生效 · 不更改默认打开方式"
    @Published var statusIsError: Bool = false

    private var suppressAutoSave = false

    init() {
        ConfigStore.ensureDefaultConfigExists()
        self.config = ConfigStore.load()
        self.isJSONLEnabled = PluginManager.queryState(for: .jsonl).isEffectivelyEnabled
        self.isMarkdownEnabled = PluginManager.queryState(for: .markdown).isEffectivelyEnabled
        self.isArchiveEnabled = PluginManager.queryState(for: .archive).isEffectivelyEnabled
    }

    func setExtensionEnabled(_ enabled: Bool, for ext: PreviewExtension) {
        switch PluginManager.setEnabled(enabled, for: ext) {
        case .success(let state):
            let effective = state.isEffectivelyEnabled
            applyState(effective, for: ext)
            statusIsError = false
            statusMessage = effective
                ? "已开启 \(ext.formatLabel) 空格预览"
                : "已关闭 \(ext.formatLabel) 空格预览"
        case .failure(let error):
            applyState(PluginManager.queryState(for: ext).isEffectivelyEnabled, for: ext)
            statusIsError = true
            statusMessage = "切换失败：\(error.localizedDescription)"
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

    func saveConfig() {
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
            try ConfigStore.save(normalized)
            statusIsError = false
            statusMessage = "已保存 · 下次按空格生效"
        } catch {
            statusIsError = true
            statusMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    func resetDefaults() {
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

    private static var maxLinesRangeCaption: String {
        "范围 \(SpaceViewerConfig.maxLinesRange.lowerBound.formatted())–\(SpaceViewerConfig.maxLinesRange.upperBound.formatted()) 行"
    }

    private static var maxLinesRangeHint: String {
        "有效范围 \(SpaceViewerConfig.maxLinesRange.lowerBound.formatted()) 至 \(SpaceViewerConfig.maxLinesRange.upperBound.formatted()) 行"
    }

    private static var maxSizeKBRangeCaption: String {
        "范围 \(SpaceViewerConfig.maxSizeKBRange.lowerBound.formatted())–\(SpaceViewerConfig.maxSizeKBRange.upperBound.formatted()) KB"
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
                        set: { vm.setExtensionEnabled($0, for: .jsonl) }
                    )) {
                        Text("启用 .jsonl 预览")
                    }
                    .toggleStyle(.switch)

                    Toggle(isOn: Binding(
                        get: { vm.isMarkdownEnabled },
                        set: { vm.setExtensionEnabled($0, for: .markdown) }
                    )) {
                        Text("启用 .md 预览")
                    }
                    .toggleStyle(.switch)

                    Toggle(isOn: Binding(
                        get: { vm.isArchiveEnabled },
                        set: { vm.setExtensionEnabled($0, for: .archive) }
                    )) {
                        Text("启用 .zip / .7z / .tar 预览")
                    }
                    .toggleStyle(.switch)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最大预览行数")
                            Text(Self.maxLinesRangeCaption)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        TextField("最大预览行数（行）", value: $vm.config.maxLines, format: .number)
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最大读取大小")
                            Text(Self.maxSizeKBRangeCaption)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        TextField("最大读取大小（KB）", value: $vm.config.maxSizeKB, format: .number)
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
        .frame(width: 390, height: 404)
        .onChange(of: vm.config) { _ in
            vm.saveConfig()
        }
    }
}
