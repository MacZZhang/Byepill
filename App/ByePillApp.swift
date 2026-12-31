import AppKit
import SwiftUI

@main
struct ByePillApp: App {
  @NSApplicationDelegateAdaptor(Lifecycle.self) private var lifecycle
  @StateObject private var model = AppModel()
  @Environment(\.openWindow) private var openWindow
  var body: some Scene {
    Window(Text(verbatim: Branding.displayName), id: "main") {
      MainPane(model: model)
        .onAppear { model.start() }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in model.activated() }
        .onReceive(
          DistributedNotificationCenter.default().publisher(for: MonitorIdentity.iconChanged)
        ) { _ in model.iconChanged() }
        .onReceive(
          NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.didTerminateApplicationNotification)
        ) { note in
          if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.bundleIdentifier == MonitorIdentity.id
          {
            model.monitorChanged()
          }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: MonitorIdentity.updated))
      {
        _ in model.monitorChanged()
      }
        .onReceive(DistributedNotificationCenter.default().publisher(for: MonitorIdentity.paused)) {
          _ in model.monitorChanged()
        }
    }
    .windowStyle(.hiddenTitleBar)
    .windowToolbarStyle(.unified(showsTitle: false))
    .windowResizability(.contentSize)
    .defaultLaunchBehavior(.presented)
    .restorationBehavior(.disabled)
    .defaultPosition(.center)
    .commands {
      CommandMenu("操作") {
        Button("重新检查") { model.retry() }.keyboardShortcut("r").disabled(!model.ready)
        Button("查看当前设置…") { model.details() }.disabled(!model.ready || model.state == nil)
        Button("查看诊断信息…") { openWindow(id: DiagnosticsView.windowID) }
        if model.ready && model.state != nil && !model.blocked {
          Button("打开菜单栏设置…", action: model.openMenuSettings)
        }
        if let state = model.state, state.canRestore, !state.journal.needsReview {
          if state.journal.saved.session == nil && state.activity.visible.isEmpty {
            Button("继续隐藏新增提示") { model.perform(.resume) }.disabled(!model.canEdit)
          }
          Button("恢复显示") { model.perform(.restore()) }.disabled(!model.canEdit)
        }
        if let state = model.state, state.hasUntrackedHidden, !state.journal.needsReview {
          Button("重置全部隐藏项为系统默认…") { model.resetAll() }.disabled(!model.canEdit)
        }
        if let state = model.state, !state.canRestore, state.activity.visible.count > 1 {
          Menu("仅隐藏指定 App 的提示及小图标") {
            ForEach(state.activity.visible) { client in
              Button(client.displayName) { model.perform(.hide(client.id)) }
            }
          }.disabled(!model.canEdit)
        }
        Divider()
        Button("仅授权并查看…") { model.perform(.grant(false)) }.disabled(!model.canEdit)
        Button("重新授权…") { model.perform(.grant(true)) }.disabled(!model.canEdit)
        Button("移除本地授权记录…") { model.forget() }.disabled(
          !model.ready || model.monitoring || model.state?.canRestore == true)
      }
      CommandGroup(replacing: .help) {
        Button("开源许可与致谢…") { openWindow(id: LicenseView.windowID) }
        Divider()
        Link("MacZhang 的分享中心", destination: CreatorLink.target)
      }
    }

    Window("诊断信息", id: DiagnosticsView.windowID) {
      DiagnosticsView { model.diagnosticSnapshot() }
    }
    .defaultLaunchBehavior(.suppressed)
    .restorationBehavior(.disabled)
    .defaultSize(width: 538, height: 590)

    Window("开源许可与致谢", id: LicenseView.windowID) {
      LicenseView()
    }
    .defaultLaunchBehavior(.suppressed)
    .restorationBehavior(.disabled)
    .defaultSize(width: 670, height: 495)
  }
}

final class Lifecycle: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.activate()
    DispatchQueue.main.async {
      guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
      window.isMovableByWindowBackground = true
      window.titlebarAppearsTransparent = true
      window.toolbar?.allowsUserCustomization = false
      window.isRestorable = false
      window.makeKeyAndOrderFront(nil)
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
