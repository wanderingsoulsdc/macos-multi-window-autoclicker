import ApplicationServices
import Combine
import ClickerCore
import SwiftUI

struct AppSettingsView: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject private var notifications = RunNotifications.shared
    @State private var screenCaptureAccess = CGPreflightScreenCaptureAccess()
    @State private var settingsOpenFailed = false
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                HStack {
                    Text("系统权限").font(.headline)
                    Spacer()
                    Button("重新检测", systemImage: "arrow.clockwise") { Task { await refresh() } }
                }.padding(.bottom, 8)
                permissionRow("辅助功能", detail: operationDetail, status: operationsReady ? "已就绪" : "待授权",
                              ready: operationsReady) {
                    if !operationsReady {
                        Button("请求授权") { model.requestOperationAccess() }
                            .disabled(model.busyCount > 0)
                            .accessibilityLabel("请求辅助功能权限")
                    }
                    settingsButton("打开辅助功能", pane: .accessibility)
                }
                Rectangle().fill(palette.line).frame(height: 1)
                permissionRow("屏幕录制", detail: "截取窗口预览和找图时需要", status: screenCaptureAccess ? "已允许" : "未允许",
                              ready: screenCaptureAccess) {
                    if !screenCaptureAccess {
                        Button("请求授权") {
                            _ = CGRequestScreenCaptureAccess()
                            screenCaptureAccess = CGPreflightScreenCaptureAccess()
                        }
                        .disabled(model.busyCount > 0)
                        .accessibilityLabel("请求屏幕录制权限")
                    }
                    settingsButton("打开屏幕录制", pane: .screenRecording)
                }
                Rectangle().fill(palette.line).frame(height: 1)
                permissionRow("通知", detail: "显示任务结束横幅和通知中心记录", status: notificationStatus,
                              ready: notifications.access == .banner || notifications.access == .quiet) {
                    if notifications.access == .notRequested {
                        Button("请求授权") { Task { await notifications.requestAccess() } }
                            .disabled(model.busyCount > 0 || notifications.requesting)
                            .accessibilityLabel("请求通知权限")
                    }
                    settingsButton("打开通知设置", pane: .notifications)
                }
                Text("授权后若仍显示未就绪，请退出并重新打开应用。")
                    .font(.caption).foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
            }
            .padding(14)
            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.line).allowsHitTesting(false))
            VStack(alignment: .leading, spacing: 8) {
                Text("循环组").font(.headline)
                Picker("最大嵌套层数", selection: $model.maximumLoopDepth) {
                    ForEach(LoopGroup.nestingDepthRange, id: \.self) { level in
                        Text("\(level) 层").tag(level)
                    }
                }.fixedSize()
                Text("最外层算第 1 层。调低上限后，已有循环组仍按原方案执行。")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.line).allowsHitTesting(false))
            VStack(alignment: .leading, spacing: 11) {
                Text("任务结束提醒").font(.headline)
                HStack {
                    Toggle("任务结束时播放提示音", isOn: $notifications.playsEndSound)
                        .disabled(!notifications.canPreviewSound)
                    Spacer()
                    Button("试听提示音", systemImage: "speaker.wave.2") { notifications.playSoundPreview() }
                        .disabled(!notifications.canPreviewSound)
                }
                Text("铃声由连点器播放。横幅和通知中心记录由 macOS 管理。")
                    .font(.caption).foregroundStyle(palette.muted)
            }
            .padding(14)
            .background(palette.lifted, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.line).allowsHitTesting(false))
        }
        .padding(16)
        .frame(width: 630)
        .background(palette.paper)
        .tint(palette.accent)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .alert("无法打开系统设置", isPresented: $settingsOpenFailed) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请从苹果菜单打开「系统设置」，再前往「隐私与安全性」或「通知」。")
        }
    }

    private var operationsReady: Bool { model.accessibility && model.eventAccess }

    private var operationDetail: String {
        if model.accessibility && !model.eventAccess { return "辅助功能已允许，发送鼠标事件尚未生效" }
        return "执行点击和拖动时需要"
    }

    private var notificationStatus: String {
        switch notifications.access {
        case .checking: return "检测中"
        case .notRequested: return "未请求"
        case .banner: return "横幅已开启"
        case .quiet: return "仅通知中心"
        case .disabled: return "已关闭"
        }
    }

    private func refresh() async {
        model.refreshPermissions()
        screenCaptureAccess = CGPreflightScreenCaptureAccess()
        await notifications.refresh()
    }

    private func permissionRow<Actions: View>(
        _ title: String, detail: String, status: String, ready: Bool, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(palette.muted)
            }
            Spacer(minLength: 0)
            Label(status, systemImage: ready ? "checkmark.circle.fill" : "circle")
                .font(.caption).foregroundStyle(ready ? palette.accent : palette.muted)
            actions()
        }
        .padding(.vertical, 9)
        .controlSize(.small)
    }

    private func settingsButton(_ title: String, pane: SystemPermissionPane) -> some View {
        Button(title) {
            let workspace = NSWorkspace.shared
            if workspace.open(pane.url) { return }
            if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences"),
               workspace.open(settings) { return }
            settingsOpenFailed = true
        }
    }
}

private enum SystemPermissionPane {
    case accessibility, screenRecording, notifications

    var url: URL {
        var components = URLComponents()
        components.scheme = "x-apple.systempreferences"
        switch self {
        case .accessibility:
            components.path = "com.apple.settings.PrivacySecurity.extension"
            components.query = "Privacy_Accessibility"
        case .screenRecording:
            components.path = "com.apple.settings.PrivacySecurity.extension"
            components.query = "Privacy_ScreenCapture"
        case .notifications:
            components.path = "com.apple.Notifications-Settings.extension"
            if let id = Bundle.main.bundleIdentifier {
                components.queryItems = [URLQueryItem(name: "id", value: id)]
            }
        }
        return components.url!
    }
}
