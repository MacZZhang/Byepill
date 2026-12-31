// SPDX-License-Identifier: GPL-3.0-only
import AppKit

extension AppModel {
  // Read the last foreground result. Re-running the regular checks here would
  // resolve bookmarks and could change state just by opening a window.
  func diagnosticSnapshot() -> DiagnosticSnapshot {
    let bundle = Bundle.main
    let version =
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    #if DEBUG
      let configuration = "Debug"
    #else
      let configuration = "Release"
    #endif
    let access = DiagnosticSnapshot.Access(
      supported: supported, busy: taskLabel != nil, blocked: blocked, failed: failed,
      hasResult: state != nil)
    let session = access == .ready ? state?.journal.saved.session : nil
    return DiagnosticSnapshot(
      version: "\(version) (\(build)) · \(configuration)",
      system: ProcessInfo.processInfo.operatingSystemVersion, captured: Date(),
      launched: NSRunningApplication.current.launchDate,
      fileUpdated: Self.fileUpdated(bundle.executableURL),
      helper: Self.helperSnapshot(session: session), access: access, state: state,
      readAt: settingsReadAt, observation: iconObservation, notices: showNotices)
  }

  private static func helperSnapshot(session: UUID?) -> DiagnosticSnapshot.Helper {
    let apps = MonitorController.processes
    guard apps.count == 1, let app = apps.first else { return .init(count: apps.count) }
    let expected = Bundle.main.bundleURL.appendingPathComponent(MonitorIdentity.component)
    let bundled = app.bundleURL.map {
      $0.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path
    }
    let matches =
      session.map {
        MonitorLease.isReady(in: Paths().storage, pid: app.processIdentifier, session: $0)
      } ?? false
    return .init(
      count: 1, launched: app.launchDate, fromThisBundle: bundled,
      fileUpdated: bundled == true ? fileUpdated(app.executableURL) : nil,
      matchesSession: matches)
  }

  private static func fileUpdated(_ executable: URL?) -> Date? {
    guard let executable else { return nil }
    // Xcode can put the current code in a debug dylib next to a small launcher.
    let code = executable.appendingPathExtension("debug.dylib")
    return [executable, code].compactMap {
      try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }.max()
  }
}
