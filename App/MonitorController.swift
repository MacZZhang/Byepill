import Darwin
import Foundation

@MainActor enum MonitorController {
  static var processes: [BPMonitorProcess] { BPFindMonitorProcesses() }

  static var running: Bool {
    let storage = Paths().storage
    return processes.contains { MonitorLease.isReady(in: storage, pid: $0.processIdentifier) }
  }

  static func isUpToDate(session: UUID) -> Bool {
    let list = processes
    guard list.count == 1, let proc = list.first,
      MonitorLease.isReady(in: Paths().storage, pid: proc.processIdentifier, session: session)
    else { return false }
    let expected = Bundle.main.bundleURL.appendingPathComponent(MonitorIdentity.component)
      .resolvingSymlinksInPath().path
    guard proc.bundleURL?.resolvingSymlinksInPath().path == expected else { return false }
    if let launched = proc.launchDate, let exe = proc.executableURL {
      let debugDylib = exe.appendingPathExtension("debug.dylib")
      let updated = [exe, debugDylib].compactMap {
        try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      }.max()
      if let updated, updated.timeIntervalSince(launched) > 1 { return false }
    }
    return true
  }

  static func start(session: UUID) async throws {
    if isUpToDate(session: session) {
      return
    }
    let directory = Paths().storage
    if !processes.isEmpty { try await stop() }
    let url = Bundle.main.bundleURL.appendingPathComponent(MonitorIdentity.component)
    guard let bundle = Bundle(url: url), bundle.bundleIdentifier == MonitorIdentity.id,
      let executable = bundle.executableURL
    else {
      throw Failure("找不到内置助手，请重新安装完整 App。")
    }
    // Launch our own bundled child in the user's existing app context. It still
    // has to resolve and verify the exact file grant before it can report ready.
    let child = Process()
    child.executableURL = executable
    child.arguments = ["--display-session", session.uuidString]
    child.standardInput = FileHandle.nullDevice
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
    for _ in 0..<80 {
      guard child.isRunning else { break }
      if MonitorLease.isReady(in: directory, pid: child.processIdentifier, session: session),
        processes.contains(where: { $0.processIdentifier == child.processIdentifier })
      {
        return
      }
      try await Task.sleep(for: .milliseconds(75))
    }
    if child.isRunning {
      _ = kill(child.processIdentifier, SIGTERM)
    }
    throw Failure("持续隐藏未能启动。请在“操作”菜单重新授权，或点“继续隐藏”重试。")
  }

  static func stop() async throws {
    let targets = processes.map(\.processIdentifier)
    guard !targets.isEmpty else { return }
    for pid in targets { _ = kill(pid, SIGTERM) }
    for _ in 0..<150 {
      let live = Set(processes.map(\.processIdentifier))
      if targets.allSatisfy({ !live.contains($0) }) { return }
      try await Task.sleep(for: .milliseconds(150))
    }
    throw Failure("助手仍在确认上一次操作，请稍后再试。")
  }
}
