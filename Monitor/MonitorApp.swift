import CoreFoundation
import Darwin
import Foundation
import OSLog

@main @MainActor
final class MonitorApp {
  private let paths = Paths()
  private lazy var records = RecordStore(directory: paths.storage)
  private lazy var store = SystemPreferences(paths: paths)
  private lazy var engine = Engine(store: store, records: records)
  private lazy var grant = BookmarkGrant(paths, folder: false)
  private lazy var controlGrant = BookmarkGrant(paths, folder: true)
  private var lease: MonitorLease?
  private var ready = false
  private let notice = NoticePresenter()
  private lazy var preference = NoticePreference(directory: paths.storage)
  private var session: UUID?
  private var suspended = false
  private var lifecycle: DisplayLifecycle?
  private var sources = SessionSources()
  private var watch: ActivityWatch?
  private var axWatch: ActivityWatch?
  private var eventTapObserver: BPDarwinObserver?
  private var hiddenClientsObserver: BPDarwinObserver?
  private var noticeObserver: NSObjectProtocol?
  private var sigtermSource: DispatchSourceSignal?
  private var sigintSource: DispatchSourceSignal?
  private let logger = Logger(subsystem: MonitorIdentity.id, category: "MenuIcon")
  private var lastIcon: MenuIcon?
  private var selfWriteDeadline: ContinuousClock.Instant = .now
  private var lastReapplyAt: ContinuousClock.Instant?
  private lazy var iconCheck = MenuIconCheck(
    settling: [
      .milliseconds(120), .milliseconds(220), .milliseconds(400), .milliseconds(1800),
    ],
    recreationDelays: [.milliseconds(300), .milliseconds(1100), .milliseconds(2500)],
    recreated: { [weak self] in self?.store.menuExtraRecreated() == true },
    reapply: { [weak self] value in await self?.reapplyMenu(for: value) ?? false },
    publish: { [weak self] value in
      guard let self, self.ready, !self.finishing, !self.suspended, self.lastIcon != value
      else { return }
      self.lastIcon = value
      self.logger.info("Menu icon assessment: \(value.rawValue, privacy: .public)")
      // Let the foreground process take its own sample.
      DistributedNotificationCenter.default().postNotificationName(
        MonitorIdentity.iconChanged, object: nil, userInfo: nil, deliverImmediately: true)
    })
  private var saving = false
  private var finishing = false
  private var quitRequested = false
  private var retries = 0

  static func main() {
    let args = CommandLine.arguments
    if args.count == 2, args[1] == "--present-notice" {
      NoticeSubprocessApp.run()
    }
    guard args.count == 3, args[1] == "--display-session", Paths.compatible else {
      return
    }
    // Run the long-lived daemon on CoreFoundation's main run loop without
    // initializing NSApplication, WindowServer or QuartzCore (~2 MB footprint).
    let monitor = MonitorApp()
    guard monitor.start(sessionArg: args[2]) else { return }
    malloc_zone_pressure_relief(nil, 0)
    withExtendedLifetime(monitor) { CFRunLoopRun() }
  }

  private func start(sessionArg: String) -> Bool {
    guard !OtherManager.isRunning(), (try? Paths.prepare(paths.storage)) != nil,
      let initial = try? records.read(), let id = initial.saved.session, !initial.needsReview,
      id.uuidString == sessionArg,
      let lease = MonitorLease(in: paths.storage, session: id),
      grant.restore(refreshBookmark: false)
    else {
      return false
    }
    session = id
    self.lease = lease
    installSignalHandlers()

    noticeObserver = DistributedNotificationCenter.default().addObserver(
      forName: MonitorIdentity.noticeChanged, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.noticePreferenceChanged() }
    }

    lifecycle = DisplayLifecycle(
      headless: true,
      resumeHint: { [weak self] in self?.resumeCheck() },
      changed: { [weak self] suspended in
        if suspended { self?.suspendCheck() } else { self?.resumeCheck() }
      })
    suspended = lifecycle?.suspended == true

    axWatch = ActivityWatch(
      url: paths.anyHostAX, allowMissing: true,
      changed: { [weak self] in self?.anyHostChanged() })

    eventTapObserver = BPDarwinObserver(name: "com.apple.coregraphics.eventTapAdded") {
      [weak self] in
      MainActor.assumeIsolated { self?.externalActivityHint() }
    }

    hiddenClientsObserver = BPDarwinObserver(
      name: "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"
    ) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, ContinuousClock.now >= self.selfWriteDeadline else { return }
        self.externalActivityHint()
      }
    }

    watch = ActivityWatch(
      url: paths.activity, changed: { [weak self] in self?.check() },
      failed: { [weak self] in self?.pause("文件暂时不可用，请在主窗口点“继续隐藏”。") })
    watch?.start()
    return !finishing
  }

  private func installSignalHandlers() {
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.requestQuit() } }
    term.resume()
    sigtermSource = term

    let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    intr.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.requestQuit() } }
    intr.resume()
    sigintSource = intr
  }

  private func requestQuit() {
    guard !quitRequested else { return }
    finishing = true
    quitRequested = true
    lifecycle?.stop()
    iconCheck.stop()
    if !saving { terminateCleanly() }
  }

  private func terminateCleanly(preserveWarning: Bool = false, notifyApp: Bool = true) {
    iconCheck.stop()
    watch?.stop()
    axWatch?.stop()
    eventTapObserver?.invalidate()
    eventTapObserver = nil
    hiddenClientsObserver?.invalidate()
    hiddenClientsObserver = nil
    lifecycle?.stop()
    if let noticeObserver {
      DistributedNotificationCenter.default().removeObserver(noticeObserver)
      self.noticeObserver = nil
    }
    notice.shutdown(preserveVisibleWarning: preserveWarning)
    lease = nil
    if notifyApp {
      DistributedNotificationCenter.default().postNotificationName(
        MonitorIdentity.updated, object: nil, userInfo: nil, deliverImmediately: true)
    }
    CFRunLoopStop(CFRunLoopGetMain())
    exit(0)
  }

  private func noticePreferenceChanged() {
    if !preference.enabled { notice.dismissActivities() }
  }

  private func anyHostChanged() {
    guard ready, !finishing, !suspended, store.menuExtraRecreated() else { return }
    iconCheck.checkRecreation(force: false)
  }

  private func externalActivityHint() {
    guard ready, !finishing, !suspended else { return }
    watch?.schedule()
    iconCheck.checkRecreation(force: false)
  }

  private func resumeCheck() {
    guard !finishing else { return }
    suspended = false
    iconCheck.afterWake()
    watch?.schedule()
  }

  private func suspendCheck() {
    suspended = true
    notice.dismissActivities()
    iconCheck.stop()
    lastIcon = nil
    malloc_zone_pressure_relief(nil, 0)
  }

  private func reapplyMenu(for icon: MenuIcon) async -> Bool {
    guard ready, !finishing, !suspended, !saving, !Task.isCancelled, let session,
      Paths.identity(grant.bookmark) != nil,
      controlGrant.restore(refreshBookmark: false)
    else { return false }

    if let last = lastReapplyAt {
      let elapsed = ContinuousClock.now - last
      if elapsed < .milliseconds(1200) {
        if !store.menuExtraRecreated() && icon != .visible {
          return false
        }
        try? await Task.sleep(for: .milliseconds(1200) - elapsed)
        guard ready, !finishing, !suspended, !saving, !Task.isCancelled else { return false }
      }
    }

    saving = true
    defer { finishSaving() }
    do {
      let recreated = store.menuExtraRecreated()
      let needsArm = store.menuExtraNeedsArming()
      let requireSource = (icon == .unverified) && !recreated && !needsArm
      let reapplied = try await engine.reapplyHiddenMenu(
        session: session, requireActiveSource: requireSource)
      if reapplied {
        lastReapplyAt = .now
        axWatch?.schedule()
        logger.info("Reapplied the menu icon setting")
      }
      return reapplied
    } catch is CancellationError {
      return false
    } catch {
      logger.notice("Menu icon refresh failed: \(error.localizedDescription, privacy: .private)")
      if (try? records.read())?.menuRefreshPending == true {
        pause("菜单栏图标设置未能确认，请在主窗口核对并恢复。")
      }
      return false
    }
  }

  private func finishSaving() {
    saving = false
    malloc_zone_pressure_relief(nil, 0)
    if quitRequested {
      terminateCleanly()
    } else if !finishing {
      watch?.schedule()
    }
  }

  private func pause(_ reason: String) {
    guard !finishing else { return }
    iconCheck.stop()
    watch?.stop()
    axWatch?.stop()
    eventTapObserver?.invalidate()
    hiddenClientsObserver?.invalidate()
    finishing = true
    lease = nil
    if !ready {
      terminateCleanly(notifyApp: false)
      return
    }
    lifecycle?.stop()
    let shouldWarn = !suspended
    Task {
      if shouldWarn { await notice.warning(reason) }
      DistributedNotificationCenter.default().postNotificationName(
        MonitorIdentity.paused, object: nil, userInfo: nil, deliverImmediately: true)
      terminateCleanly(preserveWarning: shouldWarn, notifyApp: false)
    }
  }

  private func retry() {
    retries += 1
    if retries > 10 { pause("系统偏好未能同步，请稍后重新检查。") } else { watch?.schedule() }
  }

  private func check() {
    guard !saving, !finishing, !suspended || !ready else { return }
    do {
      let journal = try records.read()
      guard !journal.needsReview else {
        pause("有未确认的修改。")
        return
      }
      guard let session, journal.saved.session == session,
        Paths.identity(grant.bookmark) != nil
      else {
        terminateCleanly()
        return
      }
      if !Paths.writable(paths.activity) && !grant.restore(refreshBookmark: false) {
        pause("文件授权已失效，请在主窗口重新授权。")
        return
      }
      let showNotice = preference.enabled
      let list = try store.activity(forNotice: showNotice)
      let justStarted = !ready
      if justStarted {
        guard lease?.ready() == true else {
          terminateCleanly(notifyApp: false)
          return
        }
        ready = true
        axWatch?.start()
        if !suspended {
          let needsFlip = store.menuExtraRecreated() || store.menuExtraNeedsArming()
          iconCheck.checkRecreation(force: needsFlip)
        }
      }
      guard !suspended else { return }
      let newItems = sources.candidates(list)
      guard !newItems.isEmpty else {
        retries = 0
        if !justStarted && (sources.activatedExisting || store.menuExtraRecreated()) {
          iconCheck.checkRecreation(force: false)
        }
        malloc_zone_pressure_relief(nil, 0)
        return
      }
      guard !OtherManager.isRunning() else {
        pause("检测到其他管理工具。")
        return
      }
      saving = true
      Task {
        defer { finishSaving() }
        if showNotice, !(await notice.announce(newItems, details: list.details)) {
          pause("暂时无法显示新的活动来源。")
          return
        }
        do {
          selfWriteDeadline = ContinuousClock.now + .milliseconds(450)
          let updated = try await engine.includeSources(newItems, expected: journal)
          _ = sources.candidates(updated)
          if !suspended && !finishing {
            axWatch?.schedule()
            iconCheck.checkRecreation(force: store.menuExtraNeedsArming())
          }
          retries = 0
          DistributedNotificationCenter.default().postNotificationName(
            MonitorIdentity.updated, object: nil, userInfo: nil, deliverImmediately: true)
        } catch PreferenceError.conflict, PreferenceError.busy {
          retry()
        } catch {
          pause("本次修改未能确认，请重新检查。")
        }
      }
    } catch PreferenceError.unsynced { retry() } catch { pause("无法读取已授权的文件。") }
  }
}
