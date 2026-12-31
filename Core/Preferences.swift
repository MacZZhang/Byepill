import Darwin
import Foundation

struct Paths: Sendable {
  let activity, folder, menu, anyHostAX, storage: URL
  init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
    let library = home.appendingPathComponent("Library", isDirectory: true)
    activity = library.appendingPathComponent("Preferences/com.apple.universalaccess.plist")
    anyHostAX = library.appendingPathComponent(
      "Preferences/com.apple.accessibility.AXVisualSupportAgent.plist")
    folder = library.appendingPathComponent(
      "Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
    menu = folder.appendingPathComponent("group.com.apple.controlcenter.plist")
    storage = library.appendingPathComponent(
      "Application Support/com.maczhang.ByePill", isDirectory: true)
  }
  static func prepare(_ directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
      (info.st_mode & S_IFMT) == S_IFDIR, (info.st_mode & 0o077) == 0
    else {
      throw Failure("本地记录目录不是当前用户的私有目录，已停止操作。")
    }
  }
  static func identity(_ url: URL, directory: Bool = false) -> UInt64? {
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
      (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG)
    else { return nil }
    return info.st_ino
  }
  // Private app records are single files. Never recurse into an unexpected
  // directory or follow a symbolic link when removing one.
  static func removeLocalFile(_ file: URL) throws {
    guard file.isFileURL else { throw PreferenceError.invalid }
    if unlink(file.path) != 0 && errno != ENOENT {
      throw Failure("无法移除本地文件 \(file.lastPathComponent)，请检查文件类型与访问权限。")
    }
  }
  static func writable(_ url: URL) -> Bool {
    guard identity(url) != nil else { return false }
    let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 { return false }
    close(fd)
    return true
  }
  static func writableDirectory(_ url: URL) -> Bool {
    guard identity(url, directory: true) != nil else { return false }
    return access(url.path, R_OK | W_OK | X_OK) == 0
  }
  static var compatible: Bool {
    Platform.supports(ProcessInfo.processInfo.operatingSystemVersion) && getuid() != 0
  }
}

protocol Preferences: Sendable {
  func activity() throws -> ActivityList
  func menu() throws -> MenuDocument
  func writeActivity(_ value: [String]?, expected: ActivityList) throws
  func writeMenu(_ value: MenuValue, expected: MenuDocument) throws
  func menuExtraRecreated() -> Bool
  func menuExtraNeedsArming() -> Bool
  func resetMenuExtraSignal(clear: Bool)
}

extension Preferences {
  func menuExtraRecreated() -> Bool { false }
  func menuExtraNeedsArming() -> Bool { false }
  func resetMenuExtraSignal(clear: Bool) {}
}

struct SystemPreferences: Preferences {
  let paths: Paths
  private let activityDomain = "com.apple.universalaccess"
  private var menuDomain: String { paths.menu.deletingPathExtension().path }
  private let listKey = "APIUsageLiveActivityHiddenClients"
  private let menuKey = "trackedApplications"

  private func read(_ url: URL, _ domain: String, _ key: String) throws -> [String: Any] {
    guard Paths.compatible else { throw PreferenceError.unsupported }
    guard Paths.identity(url) != nil else { throw PreferenceError.denied }
    _ = CFPreferencesSynchronize(
      domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    let cached = CFPreferencesCopyValue(
      key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    let data = try Data(contentsOf: url)
    guard
      let dict = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw PreferenceError.invalid }
    if cached != nil || dict[key] != nil {
      guard let disk = dict[key] as? NSObject, let cached, disk.isEqual(cached)
      else { throw PreferenceError.unsynced }
    }
    return dict
  }

  func activity() throws -> ActivityList { try activity(forNotice: false) }

  func activity(forNotice: Bool) throws -> ActivityList {
    let source = try read(paths.activity, activityDomain, listKey)
    return try ActivityList.decode(
      list: source[listKey], use: source["DisplayInUseState"], forNotice: forNotice)
  }

  func menu() throws -> MenuDocument {
    guard Paths.compatible else { throw PreferenceError.unsupported }
    if Paths.identity(paths.menu) == nil {
      guard Paths.writableDirectory(paths.folder) else { throw PreferenceError.denied }
      _ = CFPreferencesSynchronize(
        menuDomain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
      let cached = CFPreferencesCopyValue(
        menuKey as CFString, menuDomain as CFString, kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost)
      if cached != nil { throw PreferenceError.unsynced }
      return try MenuDocument(nil)
    }
    let value = try read(paths.menu, menuDomain, menuKey)[menuKey]
    if value != nil && !(value is Data) { throw PreferenceError.invalid }
    return try MenuDocument(value as? Data)
  }

  private func write(_ url: URL, _ domain: String, _ key: String, _ value: CFPropertyList?) throws {
    let canWrite =
      Paths.writable(url) || (url == paths.menu && Paths.writableDirectory(paths.folder))
    guard Paths.compatible, canWrite else { throw PreferenceError.denied }
    CFPreferencesSetValue(
      key as CFString, value, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    guard
      CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    else { throw PreferenceError.unsynced }
  }

  func writeActivity(_ value: [String]?, expected: ActivityList) throws {
    let current = try activity()
    guard current.hidden == expected.hidden,
      Set(current.clients.map(\.id)) == Set(expected.clients.map(\.id))
    else { throw PreferenceError.conflict }
    try write(paths.activity, activityDomain, listKey, value.map { $0 as CFArray })
    _ = notify_post("com.apple.accessibility.api-usage.live-activity-hidden-clients.changed")
  }

  func writeMenu(_ value: MenuValue, expected: MenuDocument) throws {
    let data = try expected.changing(to: value)
    guard try menu().raw == expected.raw else { throw PreferenceError.conflict }
    try write(paths.menu, menuDomain, menuKey, data.map { $0 as CFData })
  }

  func menuExtraRecreated() -> Bool { BPMenuExtraRecreatedSignal() }
  func menuExtraNeedsArming() -> Bool { BPMenuExtraNeedsArming() }
  func resetMenuExtraSignal(clear: Bool) { _ = BPResetMenuExtraRecreatedSignal(clear) }
}

// Pure Foundation bookmark holder shared with the headless background monitor.
@MainActor
final class BookmarkGrant {
  let item: URL
  let file: URL
  let bookmark: URL
  let folder: Bool
  private var scope: URL?

  init(_ paths: Paths, folder: Bool) {
    self.folder = folder
    item = folder ? paths.folder : paths.activity
    file = folder ? paths.menu : paths.activity
    bookmark = paths.storage.appendingPathComponent(
      folder ? "control.bookmark" : "activity.bookmark")
  }

  func matches(_ url: URL) -> Bool {
    url.isFileURL && url.standardizedFileURL.path == item.standardizedFileURL.path
  }

  func use(_ url: URL) -> Bool {
    guard matches(url) else { return false }
    let held = url.startAccessingSecurityScopedResource()
    let permitted =
      folder
      ? (Paths.writable(file) || Paths.writableDirectory(item))
      : (Paths.identity(item, directory: false) != nil && Paths.writable(file))
    guard permitted else {
      if held { url.stopAccessingSecurityScopedResource() }
      return false
    }
    scope?.stopAccessingSecurityScopedResource()
    scope = held ? url : nil
    return true
  }

  func save(_ url: URL) throws {
    for option: URL.BookmarkCreationOptions in [[.withSecurityScope], []] {
      if let data = try? url.bookmarkData(
        options: option, includingResourceValuesForKeys: nil, relativeTo: nil)
      {
        try data.write(to: bookmark, options: .atomic)
        return
      }
    }
    throw Failure("无法保存访问授权，请重新选择。")
  }

  func restore(refreshBookmark: Bool = true) -> Bool {
    guard Paths.identity(bookmark) != nil, let data = try? Data(contentsOf: bookmark) else {
      return false
    }
    for option: URL.BookmarkResolutionOptions in [
      [.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting],
    ] {
      var stale = false
      if let url = try? URL(
        resolvingBookmarkData: data, options: option, relativeTo: nil, bookmarkDataIsStale: &stale),
        use(url)
      {
        if stale && refreshBookmark { try? save(url) }
        return true
      }
    }
    return false
  }

  func forget() throws {
    try Paths.removeLocalFile(bookmark)
    scope?.stopAccessingSecurityScopedResource()
    scope = nil
  }
}

enum OtherManager: Sendable {
  case previousVersion, noLive

  static func isRunning() -> Bool { current() != nil }

  static func current() -> Self? {
    // The earlier test build uses its own journal and cannot share ByePill's lock.
    // Detect a live helper only. Never take over or modify another build's session.
    if BPOtherMenuBarTipsMonitorRunning() {
      return .previousVersion
    }
    // Query the known per-user service without starting or stopping it.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["print", "gui/\(getuid())/io.nolive.agent"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus == 0 ? .noLive : nil
    } catch { return nil }
  }
}
