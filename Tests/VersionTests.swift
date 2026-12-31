import XCTest

final class VersionTests: XCTestCase {
  func testReleaseBoundary() {
    for (major, minor, patch, expected) in [
      (15, 0, 0, false), (26, 9, 0, false), (27, 2, 99, false), (27, 3, 0, true), (27, 3, 1, true),
      (27, 4, 0, true), (28, 0, 0, true),
    ] {
      let v = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
      XCTAssertEqual(Platform.supports(v), expected, "\(v)")
    }
  }
  func testOldVersionAlwaysExplains() {
    let p = Presentation.make(supported: false, busy: "", blocked: true, state: nil, failed: true)
    XCTAssertEqual(p.action, .explain)
    XCTAssertEqual(p.label, "恭喜你，并不需要我的帮助")
    XCTAssertTrue(Platform.oldExplanation.contains("macOS 27.3 及以上"))
  }
}

extension VersionTests {
  func testActivitySummarySeparatesUnconfirmedAndInactiveSources() {
    let a = Client(id: "app.one", name: "甲\n测试")
    let b = Client(id: "app.two", name: "乙")
    let c = Client(id: "app.three", name: "丙")
    let pending = Journal(
      Changes(added: ["old.one"]), proposed: Changes(added: ["old.two", a.id]))
    let state = Inspection(
      activity: ActivityList(hidden: [a.id, b.id], clients: [a, b, c]),
      menu: .systemDefault, journal: pending)
    XCTAssertEqual(
      state.activitySummary,
      "甲 测试  ·  待核对\n乙  ·  原已隐藏\n丙  ·  允许显示\n\n撤销记录中的非活跃来源\nold.one\nold.two")
  }

  func testSourceNameKeepsEmojiButCannotInjectASecondStatusLine() {
    let app = Client(id: "org.example.app", name: " \u{202E}示例\r\n \t👩‍💻\u{202C}\u{0} ")
    XCTAssertEqual(app.displayName, "示例 👩‍💻")
    XCTAssertEqual(app.id, "org.example.app")
    XCTAssertEqual(Client(id: app.id, name: "\u{200d}\u{feff}\u{200b}").displayName, app.id)
    XCTAssertEqual(Client(id: app.id, name: "العربية").displayName, "العربية")
  }

  func testNoticeTargetUsesTheSameNameRules() {
    let targets = [
      ["identityKey": "bundle:sample.blank", "displayName": "\u{202e}\u{200b}"],
      ["identityKey": "bundle:sample.valid", "displayName": "示例\n\u{202e}App"],
    ]
    let detail = AccessDetail(entry: ["activities": [["targets": targets]]])
    XCTAssertEqual(detail.subtitle(enabled: []), "已访问示例 App")
  }

  func testReviewSummaryAndControlsMatchOnlyThePendingChanges() {
    let ids = (0..<100).map { "sample.app.\($0)" }
    let changes = Changes(added: ids, originalMenu: .systemDefault, session: UUID())
    let journal = Journal(changes, menuRefreshPending: true)
    let summary = journal.reviewSummary
    XCTAssertTrue(summary.contains("跟随系统"))
    XCTAssertTrue(summary.contains("停止本次会话"))
    XCTAssertTrue(summary.contains("共 100 个 App"))
    XCTAssertEqual(summary.split(separator: "\n").suffix(100).map(String.init), ids)
    let state = Inspection(
      activity: ActivityList(hidden: ids, clients: []), menu: .allowed, journal: journal)
    for running in [true, false] {
      let ui = Presentation.make(
        supported: true, busy: nil, blocked: false, state: state, failed: false, monitoring: running)
      XCTAssertEqual(ui.action, .review)
      XCTAssertFalse(ui.confirmedHidden)
      XCTAssertFalse(ui.showsNoticeControls)
    }
  }

  func testReviewSummaryKeepsUnconfirmedSourcesAndDisclosesMissingOriginal() {
    let session = Changes(session: UUID())
    let pending = Journal(session, menuRefreshPending: true)
    XCTAssertTrue(pending.reviewSummary.contains("未记录原值"))
    XCTAssertFalse(pending.reviewSummary.contains("允许显示"))
    let other = Journal(session, proposed: Changes(added: ["source.one"]))
    XCTAssertTrue(other.reviewSummary.contains("source.one"))
    XCTAssertFalse(other.reviewSummary.contains("菜单栏图标"))
  }

  func testReadyNeedsConsent() {
    let initial = Presentation.make(
      supported: true, busy: nil, blocked: false, state: nil, failed: false)
    XCTAssertEqual(initial.action, .firstRun)
    XCTAssertEqual(initial.badge, "待授权")
  }
  func testActionColorsAndRestoreSymbol() {
    let list = ActivityList(hidden: ["example.a"], clients: [])
    let changes = Journal(Changes(added: ["example.a"]))
    for menu in [MenuValue.hidden, .allowed] {
      let state = Inspection(activity: list, menu: menu, journal: changes)
      let button = Presentation.make(
        supported: true, busy: nil, blocked: false, state: state, failed: false)
      XCTAssertEqual(button.action.tint(canRestore: state.canRestore), .blue)
      XCTAssertEqual(button.symbol, "arrow.counterclockwise")
    }
    for action in [Action.firstRun, .hide, .running] {
      XCTAssertEqual(action.tint(canRestore: false), .green)
    }
    XCTAssertEqual(Action.running.tint(canRestore: true), .blue)
    XCTAssertEqual(Action.explain.tint(canRestore: false), .gray)
  }
  func testOwnershipControlsUndo() {
    let item = Client(id: "example.a", name: "A")
    let list = ActivityList(hidden: [item.id], clients: [item])
    let outside = Inspection(activity: list, menu: .hidden, journal: Journal())
    let own = Inspection(activity: list, menu: .hidden, journal: Journal(Changes(added: [item.id])))
    XCTAssertEqual(
      Presentation.make(supported: true, busy: nil, blocked: false, state: outside, failed: false)
        .action, .resume)
    XCTAssertEqual(
      Presentation.make(supported: true, busy: nil, blocked: false, state: own, failed: false)
        .action, .restore)
    XCTAssertEqual(
      Presentation.make(supported: true, busy: "处理中", blocked: false, state: own, failed: false)
        .action, .running)
    XCTAssertEqual(
      Presentation.make(supported: true, busy: nil, blocked: true, state: own, failed: false)
        .action, .details)
  }
}

extension VersionTests {
  func testSessionStatusRequiresRunningMonitor() {
    let list = ActivityList(hidden: ["example.old"], clients: [])
    let active = Inspection(
      activity: list, menu: .hidden, journal: Journal(Changes(session: UUID())))
    let paused = Presentation.make(
      supported: true, busy: nil, blocked: false, state: active, failed: false, monitoring: false)
    XCTAssertFalse(paused.showsNoticeControls)
    XCTAssertEqual(paused.action, .resume)
    XCTAssertEqual(paused.badge, "持续隐藏已暂停")
    let running = Presentation.make(
      supported: true, busy: nil, blocked: false, state: active, failed: false, monitoring: true,
      icon: .notDetected)
    XCTAssertTrue(running.showsNoticeControls)
    XCTAssertEqual(running.badge, "持续隐藏")
    XCTAssertEqual(running.action, .restore)
    XCTAssertEqual(running.symbol, "arrow.counterclockwise")
  }
}

extension VersionTests {
  func testNoticeControlsRequireAnActiveHideSession() {
    let list = ActivityList(hidden: [], clients: [])
    let initial = Inspection(activity: list, menu: .allowed, journal: Journal())
    let external = Inspection(activity: list, menu: .hidden, journal: Journal())
    let single = Inspection(
      activity: list, menu: .hidden, journal: Journal(Changes(originalMenu: .allowed)))
    let active = Inspection(
      activity: list, menu: .hidden, journal: Journal(Changes(session: UUID())))
    func controls(_ state: Inspection?, running: Bool, busy: String? = nil) -> Bool {
      Presentation.make(
        supported: true, busy: busy, blocked: false, state: state,
        failed: false, monitoring: running
      ).showsNoticeControls
    }
    XCTAssertFalse(controls(nil, running: false))
    XCTAssertFalse(controls(initial, running: false))
    XCTAssertFalse(controls(external, running: false))
    XCTAssertFalse(controls(single, running: false))
    XCTAssertFalse(controls(active, running: false, busy: "正在启用持续隐藏…"))
    XCTAssertTrue(controls(active, running: true))
    XCTAssertTrue(controls(active, running: true, busy: "正在检查…"))
    XCTAssertFalse(controls(initial, running: true))
  }

  func testResetSummaryListsActiveAndInactiveOrphanedSources() {
    let active = Client(id: "app.active", name: "活跃应用")
    let state = Inspection(
      activity: ActivityList(hidden: ["app.active", "app.dormant"], clients: [active]),
      menu: .hidden,
      journal: Journal(Changes(session: UUID())))
    XCTAssertTrue(state.hasUntrackedHidden)
    let summary = state.resetSummary
    XCTAssertTrue(summary.contains("移除隐藏限制"))
    XCTAssertTrue(summary.contains("停止本次会话"))
    XCTAssertTrue(summary.contains("共恢复 2 个已隐藏 App"))
    XCTAssertTrue(summary.contains("活跃应用 (app.active)"))
    XCTAssertTrue(summary.contains("app.dormant"))
  }
}
