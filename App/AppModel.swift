import AppKit
import Combine

@MainActor
final class AppModel: ObservableObject {
  private let engine: Engine
  private let noticePreference: NoticePreference
  @Published private(set) var showNotices: Bool
  private let access: Access
  let supported: Bool
  @Published private(set) var state: Inspection? {
    didSet { settingsReadAt = state == nil ? nil : Date() }
  }
  private(set) var settingsReadAt: Date?
  @Published private(set) var taskLabel: String?
  @Published private var otherManager: OtherManager?
  var blocked: Bool { otherManager != nil }
  @Published private(set) var failed = false
  @Published private(set) var monitoring = MonitorController.running
  @Published private(set) var icon = MenuIcon.unverified
  private lazy var iconCheck = MenuIconCheck { [weak self] value in
    self?.icon = value
  }
  private var appeared = false
  private var pendingRefresh = false
  private var sleeping = false
  private var lifecycle: DisplayLifecycle?

  init() {
    let paths = Paths()
    noticePreference = NoticePreference(directory: paths.storage)
    showNotices = noticePreference.enabled
    supported = Platform.supports(ProcessInfo.processInfo.operatingSystemVersion)
    engine = Engine(
      store: SystemPreferences(paths: paths), records: RecordStore(directory: paths.storage))
    access = Access(paths)
  }

  var presentation: Presentation {
    .make(
      supported: supported, busy: taskLabel, blocked: blocked, state: state, failed: failed,
      monitoring: monitoring, icon: icon)
  }
  var iconObservation: DiagnosticSnapshot.Observation {
    .init(icon: icon, checking: iconCheck.isChecking, suspended: sleeping)
  }
  private func invalidateIcon() {
    iconCheck.stop()
    icon = .unverified
  }
  private func sleepingSoon() {
    sleeping = true
    invalidateIcon()
  }
  private func waking() {
    let first = sleeping
    sleeping = false
    guard supported, state != nil, !blocked else { return }
    iconCheck.afterWake()
    if first { monitorChanged() }
  }
  func iconChanged() {
    guard ready, !sleeping, monitoring, state?.journal.saved.session != nil, !blocked else { return }
    iconCheck.refresh()
  }
  func openMenuSettings() {
    guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"),
          NSWorkspace.shared.open(url) else {
      alert("请打开系统设置", "在「菜单栏 → 菜单栏控制」中查看 AXVisualSupportAgent。")
      return
    }
  }
  var ready: Bool { supported && taskLabel == nil }
  var canEdit: Bool { ready && !blocked }
  func updateMonitor() {
    monitoring = MonitorController.running
  }

  private func maintain(_ current: Inspection) async throws {
    guard !current.journal.needsReview else { throw PreferenceError.conflict }
    let active = try await engine.beginSession(expected: current.journal)
    state = active
    taskLabel = "正在启用持续隐藏…"
    guard let session = active.journal.saved.session else { throw PreferenceError.conflict }
    try await MonitorController.start(session: session)
  }

  func start() {
    guard !appeared else { return }
    appeared = true
    if supported {
      lifecycle = DisplayLifecycle { [weak self] suspended in
        if suspended { self?.sleepingSoon() } else { self?.waking() }
      }
      sleeping = lifecycle?.suspended == true
    }
    perform(.refresh, resumeSession: true)
  }
  func monitorChanged() {
    updateMonitor()
    if ready { refresh() } else if supported { pendingRefresh = true }
  }
  func setNotices(_ value: Bool) {
    guard presentation.showsNoticeControls, value != showNotices else { return }
    do {
      try noticePreference.save(value)
      showNotices = value
      DistributedNotificationCenter.default().postNotificationName(
        MonitorIdentity.noticeChanged, object: nil, userInfo: nil, deliverImmediately: true)
    } catch { alert("无法保存提示设置", error.localizedDescription) }
  }
  func activated() {
    showNotices = noticePreference.enabled
    updateMonitor()
    guard appeared, ready else { return }
    refresh()
  }

  @discardableResult
  func alert(_ title: String, _ text: String, confirm: String = "好", cancel: Bool = false) -> Bool {
    let panel = NSAlert()
    panel.alertStyle = .informational
    panel.messageText = title
    panel.informativeText = text
    panel.addButton(withTitle: confirm)
    if cancel { panel.addButton(withTitle: "取消") }
    return panel.runModal() == .alertFirstButtonReturn
  }

  func primary() {
    switch presentation.action {
    case .explain: alert("无需隐藏", Platform.oldExplanation)
    case .firstRun, .hide: perform(.hide(nil))
    case .resume: perform(.resume)
    case .restore: restoreOrOfferFullReset()
    case .review: review()
    case .details: details()
    case .refresh: retry()
    case .running: break
    }
  }

  func details() {
    if let otherManager {
      switch otherManager {
      case .previousVersion:
        alert("旧版助手正在运行", "请先在旧版中点“恢复显示”，再回到这里按 ⌘R。旧版的授权和撤销记录会由旧版管理。")
      case .noLive:
        alert("NoLive 正在管理提示", "为避免两个工具覆盖彼此的修改，请先停止 NoLive，再选择“操作 → 重新检查”。")
      }
      return
    }
    guard let state else { return }
    var text = "图标设置 · " + DiagnosticSnapshot.menuText(state.menu)
    text += "\n图标实测 · " + iconObservation.text + "\n"
    if icon != .notDetected || state.menu != .hidden {
      text += "可在「系统设置 → 菜单栏 → 菜单栏控制」查看 AXVisualSupportAgent。系统唤醒后，图标可能和开关状态不同。\n"
    }
    text += "\n实时活动\n" + state.activitySummary
    if state.journal.needsReview {
      text += "\n\n上次操作有待核对的更改。请回主窗口点“核对并恢复”，确认清单后再恢复显示。"
    } else if monitoring {
      text += "\n\n退出主 App 后，助手仍会处理新增实时活动和唤醒后重现的小图标。恢复显示时停止。重新登录后请打开一次主 App。"
    } else if state.journal.saved.session != nil {
      text += "\n\n持续隐藏已暂停。可点“继续隐藏”重试，或从“操作”菜单恢复显示。"
    } else {
      text += "\n\n当前没有在后台处理新增来源。"
    }
    if presentation.showsNoticeControls {
      text += showNotices ? "\n新增 App 的 3 秒提示已开启。" : "\n新增 App 的 3 秒提示已关闭，可在这里查看来源。"
    } else {
      text += "\n当前没有启用 3 秒活动提醒。"
    }
    if state.activity.skipped > 0 { text += "\n另有 \(state.activity.skipped) 项无法识别，已跳过。" }
    text += "\n\n图标实测无需新增授权，无法确认时会标明。隐藏提示不会撤销 App 的控制权限。"
    if !state.canRestore && state.hidden {
      text += " 当前设置并非由本工具修改，没有可撤销的记录。"
    }
    if state.hasUntrackedHidden && !state.journal.needsReview {
      text += " 若需将旧版或其他工具残留的隐藏项目一并恢复，可使用“操作 → 重置全部隐藏项为系统默认…”。"
    }
    let panel = NSAlert()
    panel.messageText = "当前设置"
    panel.alertStyle = .informational
    panel.accessoryView = textArea(text)
    panel.addButton(withTitle: "好")
    panel.runModal()
  }

  private func textArea(_ text: String) -> NSScrollView {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 370, height: 250))
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    let view = NSTextView(frame: scroll.contentView.bounds)
    view.autoresizingMask = [.width]
    view.isEditable = false
    view.drawsBackground = false
    view.font = .systemFont(ofSize: 13)
    view.textColor = .labelColor
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.string = text
    scroll.documentView = view
    return scroll
  }

  private func review() {
    guard let journal = state?.journal, journal.needsReview else { return }
    let panel = NSAlert()
    panel.messageText = "恢复这些显示设置？"
    panel.informativeText = "上次操作未能确认结果。若后来手动更改过清单里的项目，请先取消并核对当前设置。"
    panel.accessoryView = textArea(journal.reviewSummary)
    panel.addButton(withTitle: "恢复显示")
    panel.addButton(withTitle: "取消")
    guard panel.runModal() == .alertFirstButtonReturn else { return }
    guard ready, !blocked, !failed, state?.journal == journal else {
      alert("请重新核对", "确认期间状态发生了变化。未执行恢复，请重新检查清单。")
      return
    }
    perform(.restore(reviewed: journal))
  }

  private func restoreOrOfferFullReset() {
    guard let current = state, !current.journal.needsReview,
      current.journal.saved.added.isEmpty, current.journal.saved.originalMenu == nil,
      current.hasUntrackedHidden
    else {
      perform(.restore())
      return
    }
    let panel = NSAlert()
    panel.messageText = "恢复全部已隐藏的提示？"
    panel.informativeText =
      "本地没有这些项目的撤销记录（可能来自卸载前的旧版或其他工具）。选择“全部恢复显示”可将下列已隐藏项目全部恢复为系统默认；选择“仅停止助手”则保留现有隐藏设置。"
    panel.accessoryView = textArea(current.resetSummary)
    panel.addButton(withTitle: "全部恢复显示")
    panel.addButton(withTitle: "仅停止助手")
    panel.addButton(withTitle: "取消")
    switch panel.runModal() {
    case .alertFirstButtonReturn:
      guard ready, !blocked, !failed, state == current else {
        alert("请重新核对", "确认期间状态发生了变化。未执行重置，请重新检查当前设置。")
        return
      }
      perform(.resetAll)
    case .alertSecondButtonReturn:
      perform(.restore())
    default:
      return
    }
  }

  func resetAll() {
    guard let current = state, !current.journal.needsReview,
      current.hasUntrackedHidden || current.canRestore
    else { return }
    let panel = NSAlert()
    panel.messageText = "重置全部隐藏项为系统默认？"
    panel.informativeText =
      "这会恢复系统当前记录的所有已隐藏实时活动（包括旧版或其他工具留下的项目），并移除菜单栏小图标的隐藏限制。"
    panel.accessoryView = textArea(current.resetSummary)
    panel.addButton(withTitle: "全部恢复显示")
    panel.addButton(withTitle: "取消")
    guard panel.runModal() == .alertFirstButtonReturn else { return }
    guard ready, !blocked, !failed, state == current else {
      alert("请重新核对", "确认期间状态发生了变化。未执行重置，请重新检查当前设置。")
      return
    }
    perform(.resetAll)
  }
  func forget() {
    guard !MonitorController.running else {
      alert("请先恢复显示", "恢复显示后即可移除授权记录。")
      return
    }
    guard ready, alert("移除本机的授权记录？", "下次使用时需重新选择文件和文件夹。", confirm: "移除", cancel: true) else {
      return
    }
    do {
      try access.forget()
      state = nil
      invalidateIcon()
      failed = false
    } catch { alert("无法移除", error.localizedDescription) }
  }

  enum Operation {
    case refresh
    case grant(Bool)
    case hide(String?)
    case resume
    case restore(reviewed: Journal? = nil)
    case resetAll
  }
  func refresh() { perform(.refresh) }
  func perform(_ operation: Operation, showErrors: Bool = false, resumeSession: Bool = false) {
    guard ready else { return }
    taskLabel = "正在检查…"
    let previous = state
    let changesDisplay: Bool
    switch operation {
    case .hide, .restore, .resume, .resetAll: changesDisplay = true
    case .grant, .refresh: changesDisplay = false
    }
    if changesDisplay { invalidateIcon() }
    Task {
      defer {
        taskLabel = nil
        updateMonitor()
        if state == nil || failed || blocked || sleeping {
          invalidateIcon()
        } else {
          iconCheck.refresh(afterChange: changesDisplay)
        }
        if pendingRefresh {
          pendingRefresh = false
          refresh()
        }
      }
      otherManager = await Task.detached { OtherManager.current() }.value
      if blocked {
        state = nil
        return
      }
      do {
        failed = false
        switch operation {
        case .restore, .resetAll, .grant(true):
          try await MonitorController.stop()
        default: break
        }
        switch operation {
        case .refresh:
          guard access.restore() else {
            state = nil
            return
          }
        case .grant(let force):
          taskLabel = "等待授权…"
          try access.request(force: force)
        default:
          if !access.restore() {
            taskLabel = "等待授权…"
            try access.request(force: false)
          }
        }
        taskLabel = "正在核对设置…"
        let current = try await engine.inspect()
        state = current
        switch operation {
        case .refresh, .grant:
          let restart: Bool
          if case .grant(let force) = operation { restart = force } else { restart = resumeSession }
          if restart, let session = current.journal.saved.session, !current.journal.needsReview,
            !MonitorController.isUpToDate(session: session)
          {
            // Do not turn a startup issue into a failed inspection. The owner
            // must still be able to undo the changes or retry explicitly.
            taskLabel = "正在继续隐藏…"
            do { try await MonitorController.start(session: session) } catch {
              if case .grant = operation { throw error }
            }
          }
          if case .grant = operation {
            updateMonitor()
            icon = await MenuIcon.observe()
            details()
          }
        case .resume:
          guard previous?.journal == current.journal else { throw PreferenceError.conflict }
          try await maintain(current)
        case .hide(let id):
          if id == nil && previous == nil && !current.canRestore && current.hidden {
            try await maintain(current)
            return
          }
          guard !current.canRestore, current.canHide else {
            details()
            return
          }
          guard previous == nil || current == previous else { throw PreferenceError.conflict }
          taskLabel = "正在隐藏并确认…"
          state = try await engine.hide(expected: current, only: id.map { Set([$0]) })
          if id == nil, let updated = state, updated.canRestore {
            try await maintain(updated)
          }
        case .restore(let reviewed):
          guard let previous,
            previous.journal == current.journal
              || (!current.journal.needsReview && !previous.journal.needsReview
                && current.journal.saved.session != nil
                && current.journal.saved.session == previous.journal.saved.session)
          else { throw PreferenceError.conflict }
          taskLabel = "正在恢复并确认…"
          state = try await engine.restore(expected: current.journal, reviewed: reviewed)
        case .resetAll:
          guard let previous,
            previous == current
              || (!current.journal.needsReview && !previous.journal.needsReview
                && current.activity == previous.activity && current.menu == previous.menu
                && current.journal.saved.session != nil
                && current.journal.saved.session == previous.journal.saved.session)
          else { throw PreferenceError.conflict }
          taskLabel = "正在重置并确认…"
          state = try await engine.resetAll(expected: current)
        }
      } catch is CancellationError {
        if !access.restore() { state = nil }
      } catch {
        let issue = error
        if case .refresh = operation {
          failed = true
          // Never interrupt startup with a modal dialog. Clicking retry shows details.
          if showErrors { alert("无法核对设置", issue.localizedDescription) }
        } else {
          if access.restore() {
            state = try? await engine.inspect()
            failed = state == nil
          } else {
            state = nil
            failed = false
          }
          let extra = state?.canRestore == true ? "\n\n已有撤销记录，可通过“操作”菜单或主按钮核对和恢复。" : ""
          alert("操作未完成", issue.localizedDescription + extra)
        }
      }
    }
  }
  func retry() { perform(.refresh, showErrors: true) }
}
