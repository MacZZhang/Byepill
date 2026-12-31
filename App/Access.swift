import AppKit

@MainActor
final class Grant: NSObject, NSOpenSavePanelDelegate {
  private let store: BookmarkGrant
  var item: URL { store.item }
  var file: URL { store.file }
  var bookmark: URL { store.bookmark }
  var folder: Bool { store.folder }
  private weak var active: NSOpenPanel?
  private weak var hint: NSTextField?
  private var relocate = false
  private var selected: UInt64?
  private var automaticRetries = 0
  private var replaced = false
  private var locating = false
  private var started: TimeInterval = 0

  init(_ paths: Paths, folder: Bool) {
    store = BookmarkGrant(paths, folder: folder)
  }

  private func matches(_ url: URL) -> Bool { store.matches(url) }
  private func use(_ url: URL) -> Bool { store.use(url) }
  private func save(_ url: URL) throws { try store.save(url) }
  func restore(refreshBookmark: Bool = true) -> Bool {
    store.restore(refreshBookmark: refreshBookmark)
  }
  func forget() throws { try store.forget() }

  func panel(_ sender: Any, shouldEnable url: URL) -> Bool { matches(url) }
  func panel(_ sender: Any, validate url: URL) throws {
    if !matches(url) { throw Failure("请选取上方指定的项目。") }
  }
  func panelSelectionDidChange(_ sender: Any?) {
    // AppKit sometimes clears the old selection immediately on an atomic replacement.
    // Retain its identity until we have compared it to the new file at the same path.
    guard !folder else { return }
    if let url = active?.urls.first, matches(url) {
      if selected == nil { selected = Paths.identity(item) }
      showSelection()
    } else if !locating && !relocate {
      hint?.textColor = .secondaryLabelColor
      hint?.stringValue = "请选中上方指定的文件，或点「重新定位」。"
    }
  }

  private func showSelection() {
    locating = false
    hint?.textColor = .labelColor
    hint?.stringValue = "已选中目标文件，请点「允许此文件」或按回车。"
  }
  @objc private func locate() {
    automaticRetries = 0
    reopen()
  }
  private func reopen() {
    guard !relocate else { return }
    relocate = true
    active?.cancel(nil)
  }
  @objc private func copyPath() {
    locating = false
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(item.path, forType: .string)
    hint?.stringValue = "路径已复制。按 ⇧⌘G、⌘V、回车定位。"
  }
  @objc private func checkFile() {
    guard !folder, let panel = active, !relocate else { return }
    if locating {
      if let choice = panel.urls.first, matches(choice) {
        showSelection()
      } else if ProcessInfo.processInfo.systemUptime - started > 7 {
        locating = false
        hint?.stringValue = "若未选中，点「复制路径」，再按 ⇧⌘G、⌘V、回车。"
      }
    }
    guard let current = Paths.identity(item) else { return }
    guard let selected else {
      self.selected = current
      return
    }
    guard current != selected else { return }
    self.selected = current
    replaced = true
    if automaticRetries < 2, panel.isVisible,
      panel.directoryURL?.standardizedFileURL.path
        == item.deletingLastPathComponent().standardizedFileURL.path
    {
      // Never confirm user consent. A fresh panel reselects the new file on 27.3.
      automaticRetries += 1
      reopen()
    } else {
      locating = false
      hint?.stringValue = "文件已更新，请点「重新定位」后再确认。"
      hint?.textColor = .systemOrange
    }
  }
  func request(force: Bool) throws {
    if !force && restore() { return }
    automaticRetries = 0
    replaced = false
    repeat {
      relocate = false
      locating = !folder
      started = ProcessInfo.processInfo.systemUptime
      selected = Paths.identity(item, directory: folder)
      let panel = NSOpenPanel()
      active = panel
      panel.delegate = self
      panel.title = Branding.displayName
      panel.canCreateDirectories = false
      panel.allowsMultipleSelection = false
      panel.resolvesAliases = false
      panel.canChooseDirectories = folder
      panel.canChooseFiles = !folder
      panel.showsHiddenFiles = true
      // A file URL at panel creation preselects its basename on macOS 27.3.
      // Keep manual navigation available on systems that only honor the parent.
      panel.directoryURL = item
      panel.message =
        folder
        ? "2 / 2　菜单栏小图标\n请选择控制中心的 Preferences 文件夹。启用持续隐藏后，即使退出主程序，助手仍可能在唤醒后调整图标显示。点「恢复显示」可停止助手。"
        : "1 / 2　实时活动\n请确认选中 com.apple.universalaccess.plist，再点「允许此文件」。仅调整提示显示。"
      panel.prompt = folder ? "允许此文件夹" : "允许此文件"
      let text = NSTextField(
        labelWithString: folder
          ? "group.com.apple.controlcenter / Library / Preferences"
          : (replaced ? "系统已更新文件，正在重新定位…" : "正在自动选中文件，请稍等几秒…"))
      text.textColor = .secondaryLabelColor
      text.font = .systemFont(ofSize: 12)
      hint = text
      let copy = NSButton(title: "复制路径", target: self, action: #selector(copyPath))
      let refresh = NSButton(title: "重新定位", target: self, action: #selector(locate))
      let stack = NSStackView(views: [text, copy, refresh])
      stack.orientation = .horizontal
      stack.spacing = 10
      stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
      stack.frame = NSRect(x: 0, y: 0, width: 580, height: 38)
      panel.accessoryView = stack
      panel.isAccessoryViewDisclosed = true
      let timer = Timer(
        timeInterval: 0.45, target: self, selector: #selector(checkFile), userInfo: nil,
        repeats: true)
      RunLoop.main.add(timer, forMode: .common)
      NSApp.activate()
      let result = panel.runModal()
      timer.invalidate()
      panel.delegate = nil
      active = nil
      if relocate { continue }
      guard result == .OK, let url = panel.url else { throw CancellationError() }
      guard use(url) else { throw PreferenceError.denied }
      try save(url)
      return
    } while relocate
  }
}

@MainActor
final class Access {
  private let paths: Paths
  private let grants: [Grant]
  init(_ paths: Paths) {
    self.paths = paths
    grants = [Grant(paths, folder: false), Grant(paths, folder: true)]
  }
  func restore() -> Bool { grants.allSatisfy { $0.restore() } }
  func request(force: Bool) throws {
    try Paths.prepare(paths.storage)
    for grant in grants { try grant.request(force: force) }
  }
  func forget() throws {
    let records = RecordStore(directory: paths.storage)
    let lock = try records.lock()
    defer { close(lock) }
    guard try records.read() == Journal() else { throw Failure("请先恢复显示，再移除本地授权记录。") }
    for grant in grants { try grant.forget() }
  }
}
