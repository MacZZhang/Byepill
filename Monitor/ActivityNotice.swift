import AppKit
import CoreGraphics
import Darwin
import Foundation

private final class NoticePanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

struct NoticeIPCCommand: Codable, Sendable {
  struct Source: Codable, Sendable {
    let id: String
    let name: String
    let subtitle: String
  }
  enum Kind: String, Codable, Sendable {
    case announce
    case warning
    case dismiss
  }
  let kind: Kind
  var sources: [Source] = []
  var text: String = ""
}

/// A passive disclosure for each new source. Each capsule has its own lifetime,
/// so a later arrival or a write retry cannot keep an earlier one on screen.
@MainActor final class ActivityNotice {
  static let duration: Duration = .seconds(3)
  @available(macOS 26, *) private static var height: CGFloat { NoticeCapsule.height }
  private static let gap: CGFloat = 8
  private static let margin: CGFloat = 16

  private struct Notice {
    let ids: Set<String>
    let panel: NSPanel
  }
  private var notices: [Notice] = []
  var onIdle: (@MainActor () -> Void)?
  var isEmpty: Bool { notices.isEmpty }

  // Query metadata once per batch, never subscribe to events or read their contents.
  nonisolated static func enabledTaps(for details: [AccessDetail]) -> Set<AccessDetail.Tap> {
    let candidates = Set(details.flatMap(\.taps))
    guard !candidates.isEmpty else { return [] }
    var count: UInt32 = 0
    guard CGGetEventTapList(0, nil, &count) == .success, count > 0, count <= 16384 else {
      return []
    }
    var list = [CGEventTapInformation](repeating: .init(), count: Int(count))
    guard CGGetEventTapList(count, &list, &count) == .success else { return [] }
    return Set(
      list.prefix(Int(count)).compactMap { value in
        let tap = AccessDetail.Tap(id: value.eventTapID, pid: value.tappingProcess)
        return value.enabled && candidates.contains(tap) ? tap : nil
      })
  }

  func announce(_ clients: [Client], details: [String: AccessDetail]) -> Bool {
    let enabled = Self.enabledTaps(for: clients.compactMap { details[$0.id] })
    let sources = clients.map { client in
      NoticeIPCCommand.Source(
        id: client.id, name: client.name,
        subtitle: details[client.id]?.subtitle(enabled: enabled) ?? AccessDetail.fallback)
    }
    return announceResolved(sources)
  }

  func announceResolved(_ sources: [NoticeIPCCommand.Source]) -> Bool {
    guard #available(macOS 26, *), let screen = NSScreen.main, !sources.isEmpty else {
      return false
    }
    let seen = Set(notices.flatMap(\.ids))
    let fresh = sources.filter { !seen.contains($0.id) }
    guard !fresh.isEmpty else { return true }
    let subtitleByID = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0.subtitle) })
    let named = fresh.map { item -> Client in
      let client = Client(id: item.id, name: item.name)
      let clean = client.displayName
      if clean != client.id { return Client(id: client.id, name: clean) }
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: client.id).first
      let local = Client.singleLine(app?.localizedName ?? "")
      return Client(id: client.id, name: local.isEmpty ? client.id : local)
    }
    let available = screen.visibleFrame.width - 2 * Self.margin
    let groups = NoticeGroup.make(
      named, visible: seen, fits: { NoticeCapsule.fitsGroup($0, maxWidth: available) }
    ) {
      subtitleByID[$0.id] ?? AccessDetail.fallback
    }
    // Share a capsule only for identical access descriptions. Fail before
    // committing changes if a disclosure would run off the visible screen.
    let rows = max(
      1, Int((screen.visibleFrame.height - 2 * Self.margin) / (Self.height + Self.gap)))
    guard groups.count + notices.count <= rows else { return false }
    for group in groups {
      let icon = group.clients.count == 1 ? Self.icon(for: group.clients[0].id) : nil
      let shown = present(
        ids: Set(group.clients.map(\.id)), title: group.title, detail: group.detail,
        icon: icon, screen: screen)
      if !shown { return false }
    }
    return true
  }

  func dismissActivities() {
    for notice in notices where !notice.ids.isEmpty { notice.panel.orderOut(nil) }
    notices.removeAll { !$0.ids.isEmpty }
    if let screen = NSScreen.main { layout(on: screen) }
    if notices.isEmpty { onIdle?() }
  }

  func warning(_ text: String) -> Bool {
    guard #available(macOS 26, *), let screen = NSScreen.main else { return false }
    let symbol = NSImage(
      systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
    return present(ids: [], title: "持续隐藏已暂停", detail: text, icon: symbol, screen: screen)
  }

  private static func icon(for id: String) -> NSImage? {
    if let image = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon {
      return image
    }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
      url.isFileURL
    else { return nil }
    return NSWorkspace.shared.icon(forFile: url.path)
  }

  @available(macOS 26, *)
  private func present(
    ids: Set<String>, title: String, detail: String, icon: NSImage?, screen: NSScreen
  ) -> Bool {
    let clip = NoticeCapsule.make(
      title: title, detail: detail, icon: icon,
      maxWidth: screen.visibleFrame.width - 2 * Self.margin)
    let rect = clip.bounds
    let panel = NoticePanel(
      contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
      defer: false)
    panel.isReleasedWhenClosed = false
    panel.title = title + " · " + detail
    panel.isFloatingPanel = true
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    panel.contentView = clip
    notices.append(Notice(ids: ids, panel: panel))
    layout(on: screen)
    panel.orderFrontRegardless()
    guard panel.isVisible else {
      notices.removeAll { $0.panel === panel }
      return false
    }
    let deadline = ContinuousClock.now + Self.duration
    Task { [weak self, weak panel] in
      do {
        try await Task.sleep(until: deadline - .milliseconds(160), clock: .continuous)
        guard let panel else { return }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          NSAnimationContext.runAnimationGroup(
            { context in
              context.duration = 0.16
              panel.animator().alphaValue = 0
            }, completionHandler: nil)
        }
        try await Task.sleep(until: deadline, clock: .continuous)
        panel.orderOut(nil)
        self?.notices.removeAll { $0.panel === panel }
        if let current = NSScreen.main { self?.layout(on: current) }
        if self?.notices.isEmpty == true { self?.onIdle?() }
      } catch {}
    }
    return true
  }

  private func layout(on screen: NSScreen) {
    let frame = screen.visibleFrame
    for (index, item) in notices.enumerated() {
      let top = frame.maxY - Self.margin - CGFloat(index) * (item.panel.frame.height + Self.gap)
      item.panel.setFrameTopLeftPoint(
        NSPoint(x: frame.maxX - item.panel.frame.width - Self.margin, y: top))
    }
  }
}

/// On-demand UI child manager used by the headless resident monitor so AppKit,
/// WindowServer and QuartzCore are only loaded during a 3-second disclosure.
@MainActor final class NoticePresenter {
  private struct Child {
    let process: Process
    let inputFD: Int32
    let outputFD: Int32
  }
  private var child: Child?

  func announce(_ clients: [Client], details: [String: AccessDetail]) async -> Bool {
    guard !clients.isEmpty else { return false }
    let enabled = ActivityNotice.enabledTaps(for: clients.compactMap { details[$0.id] })
    let sources = clients.map { client in
      NoticeIPCCommand.Source(
        id: client.id, name: client.name,
        subtitle: details[client.id]?.subtitle(enabled: enabled) ?? AccessDetail.fallback)
    }
    return await send(NoticeIPCCommand(kind: .announce, sources: sources))
  }

  func warning(_ text: String) async {
    _ = await send(NoticeIPCCommand(kind: .warning, text: text))
  }

  func dismissActivities() {
    guard child?.process.isRunning == true else { return }
    let current = child
    Task { _ = await send(NoticeIPCCommand(kind: .dismiss), target: current) }
  }

  func shutdown(preserveVisibleWarning: Bool = false) {
    guard let current = child else { return }
    child = nil
    close(current.inputFD)
    close(current.outputFD)
    if !preserveVisibleWarning, current.process.isRunning {
      current.process.terminate()
    }
  }

  private func ensureChild() -> Child? {
    if let existing = child {
      if existing.process.isRunning { return existing }
      close(existing.inputFD)
      close(existing.outputFD)
      child = nil
    }
    guard let executable = Bundle.main.executableURL else { return nil }
    var inFDs: [Int32] = [-1, -1]
    var outFDs: [Int32] = [-1, -1]
    guard pipe(&inFDs) == 0 else { return nil }
    guard pipe(&outFDs) == 0 else {
      close(inFDs[0])
      close(inFDs[1])
      return nil
    }
    let proc = Process()
    proc.executableURL = executable
    proc.arguments = ["--present-notice"]
    proc.standardInput = FileHandle(fileDescriptor: inFDs[0], closeOnDealloc: false)
    proc.standardOutput = FileHandle(fileDescriptor: outFDs[1], closeOnDealloc: false)
    proc.standardError = FileHandle.nullDevice
    do {
      try proc.run()
    } catch {
      close(inFDs[0])
      close(inFDs[1])
      close(outFDs[0])
      close(outFDs[1])
      return nil
    }
    close(inFDs[0])
    close(outFDs[1])
    _ = fcntl(inFDs[1], F_SETFD, FD_CLOEXEC)
    _ = fcntl(outFDs[0], F_SETFD, FD_CLOEXEC)
    let created = Child(process: proc, inputFD: inFDs[1], outputFD: outFDs[0])
    child = created
    let onExit: @MainActor @Sendable (pid_t) -> Void = { [weak self] pid in
      guard let self, let active = self.child,
        active.process.processIdentifier == pid
      else { return }
      close(active.inputFD)
      close(active.outputFD)
      self.child = nil
      malloc_zone_pressure_relief(nil, 0)
    }
    proc.terminationHandler = { finished in
      let pid = finished.processIdentifier
      Task { @MainActor in onExit(pid) }
    }
    return created
  }

  private func send(_ command: NoticeIPCCommand, target: Child? = nil) async -> Bool {
    guard let active = target ?? ensureChild(),
      var payload = try? JSONEncoder().encode(command)
    else { return false }
    payload.append(0x0A)
    let inFD = active.inputFD
    let outFD = active.outputFD
    let ok = await Task.detached(priority: .userInitiated) {
      let written = payload.withUnsafeBytes { buf -> Bool in
        guard let base = buf.baseAddress else { return false }
        var offset = 0
        while offset < buf.count {
          let n = Darwin.write(inFD, base.advanced(by: offset), buf.count - offset)
          if n > 0 {
            offset += n
          } else if n < 0 && errno == EINTR {
            continue
          } else {
            return false
          }
        }
        return true
      }
      guard written else { return false }
      var pfd = pollfd(fd: outFD, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, 2500)
      guard ready > 0, (pfd.revents & Int16(POLLIN)) != 0 else { return false }
      var byte: UInt8 = 0
      var result: UInt8 = 0
      while true {
        let n = Darwin.read(outFD, &byte, 1)
        if n == 1 {
          if byte == 0x0A { break }
          if result == 0 { result = byte }
        } else if n < 0 && errno == EINTR {
          continue
        } else {
          break
        }
      }
      return result == 0x31
    }.value
    if !ok, child?.process.processIdentifier == active.process.processIdentifier {
      shutdown()
    }
    return ok
  }
}

/// Ephemeral UI presenter subprocess entry (`ByePillMonitor --present-notice`).
@MainActor final class NoticeSubprocessApp: NSObject, NSApplicationDelegate {
  private let notice = ActivityNotice()
  private var eofReached = false
  private var activeCommands = 0
  private var idleExitTask: Task<Void, Never>?

  static func run() -> Never {
    let app = NSApplication.shared
    let delegate = NoticeSubprocessApp()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
    exit(0)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    notice.onIdle = { [weak self] in self?.scheduleIdleExit() }
    scheduleIdleExit(delay: .seconds(4))
    let runCommand: @MainActor @Sendable (NoticeIPCCommand) -> Bool = { [weak self] cmd in
      self?.handle(cmd) ?? false
    }
    let finishInput: @MainActor @Sendable () -> Void = { [weak self] in
      self?.eofReached = true
      self?.scheduleIdleExit(delay: .milliseconds(50))
    }
    DispatchQueue.global(qos: .userInitiated).async {
      while let line = Swift.readLine(strippingNewline: true) {
        guard !line.isEmpty,
          let data = line.data(using: .utf8),
          let cmd = try? JSONDecoder().decode(NoticeIPCCommand.self, from: data)
        else {
          Self.reply(false)
          continue
        }
        let ok = DispatchQueue.main.sync {
          MainActor.assumeIsolated { runCommand(cmd) }
        }
        Self.reply(ok)
      }
      DispatchQueue.main.async {
        MainActor.assumeIsolated { finishInput() }
      }
    }
  }

  private nonisolated static func reply(_ ok: Bool) {
    let bytes: [UInt8] = ok ? [0x31, 0x0A] : [0x30, 0x0A]
    _ = bytes.withUnsafeBytes { Darwin.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
  }

  private func handle(_ cmd: NoticeIPCCommand) -> Bool {
    idleExitTask?.cancel()
    activeCommands += 1
    defer {
      activeCommands -= 1
      if notice.isEmpty { scheduleIdleExit() }
    }
    switch cmd.kind {
    case .announce:
      return notice.announceResolved(cmd.sources)
    case .warning:
      return notice.warning(cmd.text)
    case .dismiss:
      notice.dismissActivities()
      return true
    }
  }

  private func scheduleIdleExit(delay: Duration = .milliseconds(150)) {
    idleExitTask?.cancel()
    guard notice.isEmpty, activeCommands == 0 else { return }
    let fast = eofReached ? Duration.milliseconds(30) : delay
    idleExitTask = Task { [weak self] in
      do { try await Task.sleep(for: fast) } catch { return }
      guard let self, self.notice.isEmpty, self.activeCommands == 0 else { return }
      exit(0)
    }
  }
}
