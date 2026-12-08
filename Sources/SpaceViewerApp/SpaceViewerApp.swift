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
    @Published var isHostingEnabled: Bool
    @Published var statusMessage: String = "修改自动生效 · 不更改默认打开方式"
    @Published var statusIsError: Bool = false

    private var suppressAutoSave = false

    init() {
        ConfigStore.ensureDefaultConfigExists()
        self.config = ConfigStore.load()
        self.isHostingEnabled = PluginManager.queryState().isEffectivelyEnabled
    }

    func setHostingEnabled(_ enabled: Bool) {
        switch PluginManager.setEnabled(enabled) {
        case .success(let state):
            isHostingEnabled = state.isEffectivelyEnabled
            statusIsError = false
            statusMessage = isHostingEnabled ? "已开启 .jsonl 空格预览" : "已关闭 .jsonl 空格预览"
        case .failure(let error):
            isHostingEnabled = PluginManager.queryState().isEffectivelyEnabled
            statusIsError = true
            statusMessage = "切换失败：\(error.localizedDescription)"
        }
    }

    func saveConfig() {
        guard !suppressAutoSave else { return }
        var normalized = config
        normalized.maxLines = min(max(normalized.maxLines, 1), 10_000)
        normalized.maxSizeKB = min(max(normalized.maxSizeKB, 4), 16_384)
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
                    Text("JSONL 快速查看插件")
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
                        get: { vm.isHostingEnabled },
                        set: { vm.setHostingEnabled($0) }
                    )) {
                        Text("启用 .jsonl 预览")
                    }
                    .toggleStyle(.switch)
                }

                Section {
                    HStack {
                        Text("最大预览行数")
                        Spacer()
                        TextField("", value: $vm.config.maxLines, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .multilineTextAlignment(.trailing)
                        Text("行")
                            .foregroundColor(.secondary)
                            .frame(width: 24, alignment: .leading)
                    }

                    HStack {
                        Text("最大读取大小")
                        Spacer()
                        TextField("", value: $vm.config.maxSizeKB, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .multilineTextAlignment(.trailing)
                        Text("KB")
                            .foregroundColor(.secondary)
                            .frame(width: 24, alignment: .leading)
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
        .frame(width: 390, height: 300)
        .onChange(of: vm.config) { _ in
            vm.saveConfig()
        }
    }
}
