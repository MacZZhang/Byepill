import Darwin
import Foundation

enum MonitorIdentity {
  static let iconChanged = Notification.Name("com.maczhang.ByePill.MenuIcon.changed")
  static let noticeChanged = Notification.Name("com.maczhang.ByePill.Notice.changed")
  static let paused = Notification.Name("com.maczhang.ByePill.Monitor.paused")
  static let updated = Notification.Name("com.maczhang.ByePill.Monitor.refreshed")
  static let id = "com.maczhang.ByePill.Monitor"
  static let component = "Contents/Helpers/ByePillMonitor.app"
}

// This is a lease, not a persistent "enabled" flag. On exit or crash the
// kernel releases the lock. A leftover file cannot report a running session.
final class MonitorLease {
  private let fd: Int32
  private let session: UUID
  private static func path(_ directory: URL) -> String {
    directory.appendingPathComponent("monitor.lock").path
  }

  init?(in directory: URL, session: UUID) {
    let file = open(Self.path(directory), O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard file >= 0 else { return nil }
    var info = stat()
    guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      info.st_uid == getuid(), info.st_nlink == 1, flock(file, LOCK_EX | LOCK_NB) == 0,
      ftruncate(file, 0) == 0
    else {
      close(file)
      return nil
    }
    fd = file
    self.session = session
  }
  deinit { close(fd) }

  func ready() -> Bool {
    let bytes = Array("\(getpid()) \(session.uuidString)".utf8)
    return bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) == $0.count }
  }

  static func isReady(in directory: URL, pid: pid_t, session: UUID? = nil) -> Bool {
    let fd = open(path(directory), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    guard flock(fd, LOCK_SH | LOCK_NB) != 0, errno == EWOULDBLOCK else { return false }
    var bytes = [UInt8](repeating: 0, count: 64)
    let n = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
    guard n > 0 else { return false }
    let record = String(decoding: bytes.prefix(n), as: UTF8.self).split(separator: " ")
    guard record.count == 2, Int32(record[0]) == pid,
      let owned = UUID(uuidString: String(record[1]))
    else { return false }
    return session == nil || session == owned
  }
}

// A source explicitly re-enabled in System Settings should stay visible. Keep this
// distinction in memory; never store a snapshot of unrelated applications.
struct SessionSources {
  private var previousHidden: Set<String>?
  private var previousActive: Set<String>?
  private var hadActive = false
  private var restored = Set<String>()
  private(set) var activatedExisting = false

  mutating func candidates(_ list: ActivityList) -> [Client] {
    let hidden = Set(list.ids)
    if let previousHidden {
      restored.formUnion(previousHidden.subtracting(hidden))
      restored.subtract(hidden)
    }
    previousHidden = hidden

    let currentActive = Set(list.clients.map(\.id))
    let hasActive = !currentActive.isEmpty || list.skipped > 0
    if let previousActive {
      let newlyActiveHidden = currentActive.subtracting(previousActive).intersection(hidden)
      activatedExisting = (!hadActive && hasActive) || !newlyActiveHidden.isEmpty
    } else {
      activatedExisting = false
    }
    previousActive = currentActive
    hadActive = hasActive

    return list.visible.filter { !restored.contains($0.id) }
  }
}

// Watch a single approved file, not its entire parent directory. Reopen the
// path after atomic replacement. The timer exists only during event bursts.
@MainActor final class ActivityWatch {
  private let url: URL
  private let allowMissing: Bool
  private let changed: @MainActor () -> Void
  private let failed: @MainActor () -> Void
  private var source: DispatchSourceFileSystemObject?
  private var pending: Task<Void, Never>?
  private var active = false
  private var firstEvent: TimeInterval?
  private var identity: UInt64?

  init(
    url: URL, allowMissing: Bool = false, changed: @escaping @MainActor () -> Void,
    failed: @escaping @MainActor () -> Void = {}
  ) {
    self.url = url
    self.allowMissing = allowMissing
    self.changed = changed
    self.failed = failed
  }
  func start() {
    stop()
    active = true
    if attach() {
      changed()
    } else if !allowMissing {
      schedule()
    }
  }
  func stop() {
    active = false
    pending?.cancel()
    pending = nil
    source?.cancel()
    source = nil
    firstEvent = nil
    identity = nil
  }
  private func attach() -> Bool {
    guard let ino = Paths.identity(url) else { return false }
    if source != nil && identity == ino { return true }
    let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { return false }
    var statInfo = stat()
    guard fstat(descriptor, &statInfo) == 0, statInfo.st_ino == ino else {
      close(descriptor)
      return false
    }
    let observer = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke, .attrib],
      queue: .main)
    observer.setCancelHandler { close(descriptor) }
    observer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.schedule() } }
    source?.cancel()
    source = observer
    identity = ino
    observer.resume()
    return Paths.identity(url) == ino
  }
  func schedule() {
    guard active else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if firstEvent == nil { firstEvent = now }
    if let firstEvent, now - firstEvent >= 1, pending != nil { return }
    pending?.cancel()
    pending = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 350_000_000)
        guard let self, self.active else { return }
        for _ in 0..<8 {
          try Task.checkCancellation()
          if self.attach() {
            self.firstEvent = nil
            self.pending = nil
            self.changed()
            return
          }
          if self.allowMissing {
            self.firstEvent = nil
            self.pending = nil
            return
          }
          try await Task.sleep(nanoseconds: 250_000_000)
        }
        self.stop()
        self.failed()
      } catch {}
    }
  }
}

// Local UI preference only. The display session and undo journal stay independent.
// A missing, malformed or unreadable preference always leaves disclosures enabled.
struct NoticePreference: Sendable {
  let directory: URL
  private var file: URL { directory.appendingPathComponent("notice.json") }
  private struct Options: Codable { let showActivityNotices: Bool }

  var enabled: Bool {
    guard Paths.identity(file) != nil, let bytes = try? Data(contentsOf: file),
      let options = try? JSONDecoder().decode(Options.self, from: bytes)
    else { return true }
    return options.showActivityNotices
  }
  func save(_ enabled: Bool) throws {
    try Paths.prepare(directory)
    let data = try JSONEncoder().encode(Options(showActivityNotices: enabled))
    try data.write(to: file, options: .atomic)
  }
}
