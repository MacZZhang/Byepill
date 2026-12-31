import XCTest

final class MenuIconTests: XCTestCase {
  private func screen(_ snapshot: Inspection, icon: MenuIcon, monitoring: Bool = true)
    -> Presentation
  {
    Presentation.make(
      supported: true, busy: nil, blocked: false, state: snapshot, failed: false,
      monitoring: monitoring, icon: icon)
  }

  private let client = Client(id: "test.client", name: "Test")
  private var active: Inspection {
    Inspection(
      activity: ActivityList(hidden: [client.id], clients: [client]), menu: .hidden,
      journal: Journal(Changes(added: [client.id], originalMenu: .allowed, session: UUID())))
  }

  func testReappearingIconDoesNotDependOnNewClientsOrAChangedPreference() {
    let snapshot = active
    var sources = SessionSources()
    XCTAssertTrue(sources.candidates(snapshot.activity).isEmpty)
    XCTAssertEqual(screen(snapshot, icon: .notDetected).badge, "持续隐藏")
    XCTAssertTrue(screen(snapshot, icon: .notDetected).confirmedHidden)
    XCTAssertTrue(sources.candidates(snapshot.activity).isEmpty)
    for icon in [MenuIcon.visible, .unverified] {
      let ui = screen(snapshot, icon: icon)
      XCTAssertEqual(ui.badge, "实时活动已收起")
      XCTAssertFalse(ui.confirmedHidden)
      XCTAssertEqual(ui.action, .restore)
      XCTAssertTrue(ui.showsNoticeControls)
    }
    XCTAssertEqual(screen(snapshot, icon: .notDetected).badge, "持续隐藏")
    XCTAssertTrue(snapshot.activitiesHidden)
    XCTAssertEqual(snapshot.journal.saved.originalMenu, .allowed)
  }

  func testAnUnverifiedIconNeverGrantsSessionOrUndoOwnership() {
    let outside = Inspection(activity: active.activity, menu: .hidden, journal: Journal())
    for icon in [MenuIcon.unverified, .visible] {
      let ui = screen(outside, icon: icon, monitoring: false)
      XCTAssertEqual(ui.badge, "实时活动已收起")
      XCTAssertFalse(ui.confirmedHidden)
      XCTAssertFalse(ui.showsNoticeControls)
      XCTAssertEqual(ui.action, .resume)
      XCTAssertFalse(outside.canRestore)
    }
    let paused = screen(active, icon: .visible, monitoring: false)
    XCTAssertEqual(paused.badge, "持续隐藏已暂停")
    XCTAssertFalse(paused.showsNoticeControls)
    XCTAssertFalse(paused.confirmedHidden)
  }

  func testRestoredPreferenceAndVisibleSourceRemainIndependent() {
    let snapshot = active
    for setting in [MenuValue.allowed, .systemDefault, .absent] {
      let edited = Inspection(activity: snapshot.activity, menu: setting, journal: snapshot.journal)
      let ui = screen(edited, icon: .notDetected)
      XCTAssertEqual(ui.badge, "实时活动已收起")
      XCTAssertFalse(ui.confirmedHidden)
      XCTAssertEqual(ui.action, .restore)
    }
    let source = Inspection(
      activity: ActivityList(hidden: [], clients: [client]), menu: .hidden,
      journal: snapshot.journal)
    let ui = screen(source, icon: .notDetected)
    XCTAssertEqual(ui.badge, "显示中")
    XCTAssertFalse(ui.confirmedHidden)
    XCTAssertTrue(ui.showsNoticeControls)
    XCTAssertFalse(source.activitiesHidden)
  }

  func testEmptyAndUnknownSourcesNeverClaimAnActivityWasClosed() {
    for (skipped, badge) in [(0, "暂无实时活动"), (1, "待核对")] {
      let state = Inspection(
        activity: ActivityList(hidden: [], clients: [], skipped: skipped),
        menu: .hidden, journal: active.journal)
      for icon in [MenuIcon.visible, .unverified] {
        let ui = screen(state, icon: icon)
        XCTAssertEqual(ui.badge, badge)
        XCTAssertFalse(ui.confirmedHidden)
        XCTAssertTrue(ui.showsNoticeControls)
        XCTAssertEqual(ui.action, .restore)
      }
    }
  }

  func testSingleSelectionKeepsRemainingSourcesVisibleAndDoesNotEnableNotices() {
    let second = Client(id: "test.other", name: "Other")
    let single = Inspection(
      activity: ActivityList(hidden: [client.id], clients: [client, second]),
      menu: .hidden, journal: Journal(Changes(added: [client.id])))
    let ui = screen(single, icon: .notDetected, monitoring: false)
    XCTAssertEqual(ui.badge, "显示中")
    XCTAssertFalse(ui.confirmedHidden)
    XCTAssertFalse(ui.showsNoticeControls)
    XCTAssertEqual(ui.action, .resume)
  }

  func testOnlyMenuBarRolesAreNegativeEvidence() {
    XCTAssertEqual(MenuIcon.classifyOther(role: "AXWindow", systemBar: true), .notDetected)
    XCTAssertEqual(MenuIcon.classifyOther(role: "AXWindow", systemBar: false), .unverified)
    XCTAssertEqual(MenuIcon.classifyOther(role: "AXMenuBarItem", systemBar: false), .notDetected)
    XCTAssertEqual(MenuIcon.classifyOther(role: nil, systemBar: true), .unverified)
    XCTAssertEqual(MenuIcon.classifyOther(role: "AXSheet", systemBar: true), .unverified)
  }

  @MainActor
  func testWakeBurstAndActivationDoNotLoseLateRebuildOrKeepPolling() async throws {
    var events = [MenuIcon]()
    var probes = 0
    let check = MenuIconCheck(
      settling: [.milliseconds(25), .milliseconds(35)],
      sample: {
        probes += 1
        return probes == 1 ? .notDetected : .visible
      }, publish: { events.append($0) })
    for _ in 0..<30 { check.afterWake() }
    check.refresh()
    XCTAssertEqual(events.last, .unverified)
    for _ in 0..<100 where probes < 2 { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(events.suffix(2), [.notDetected, .visible])
    try await Task.sleep(for: .milliseconds(125))
    XCTAssertEqual(probes, 2)
  }

  @MainActor
  func testSleepCancelsPendingChecks() async throws {
    var samples = 0
    let check = MenuIconCheck(
      settling: [.milliseconds(15), .milliseconds(15)],
      sample: {
        samples += 1
        return .visible
      }, publish: { _ in })
    check.afterWake()
    check.stop()
    try await Task.sleep(for: .milliseconds(75))
    XCTAssertEqual(samples, 0)
  }

  @MainActor
  func testWakeRepairsRecreatedIconAndResamplesIt() async throws {
    var samples: [MenuIcon] = [.notDetected, .visible, .notDetected]
    var repaired = [MenuIcon]()
    var events = [MenuIcon]()
    let check = MenuIconCheck(
      settling: [.milliseconds(10), .milliseconds(15)], verificationDelay: .zero,
      sample: { samples.isEmpty ? .visible : samples.removeFirst() },
      reapply: {
        repaired.append($0)
        return true
      }, publish: { events.append($0) })
    for _ in 0..<10 { check.afterWake() }
    for _ in 0..<100 where events.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, [.visible])
    XCTAssertEqual(events, [.unverified, .notDetected, .notDetected])
  }

  @MainActor
  func testUnknownVisibilityOnlyAttemptsRecoveryAfterWake() async throws {
    var repaired = [MenuIcon]()
    var samples = 0
    let check = MenuIconCheck(
      settling: [.milliseconds(10), .milliseconds(15)], verificationDelay: .zero,
      sample: {
        samples += 1
        return .unverified
      },
      reapply: {
        repaired.append($0)
        return true
      }, publish: { _ in })
    check.refresh()
    for _ in 0..<100 where samples == 0 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(samples, 1)
    XCTAssertTrue(repaired.isEmpty)
    check.afterWake()
    for _ in 0..<100 where samples < 4 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, [.unverified])
    XCTAssertEqual(samples, 4)
  }

  @MainActor
  func testStaleObservationCannotOverrideNewerWake() async throws {
    var events = [MenuIcon]()
    var first: CheckedContinuation<MenuIcon, Never>?
    var samples = 0
    let check = MenuIconCheck(
      settling: [.milliseconds(1)],
      sample: {
        samples += 1
        if samples == 1 { return await withCheckedContinuation { first = $0 } }
        return .visible
      }, publish: { events.append($0) })
    check.refresh()
    for _ in 0..<100 where first == nil { try await Task.sleep(for: .milliseconds(5)) }
    let old = try XCTUnwrap(first)
    check.afterWake()
    for _ in 0..<100 where events.last != .visible { try await Task.sleep(for: .milliseconds(5)) }
    old.resume(returning: .notDetected)
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(events, [.unverified, .visible])
  }

  @MainActor
  func testRecreationSignalRepairsUnlockedIconWithoutAccessibilityPermission() async throws {
    var signal = false
    var repaired = 0
    var events = [MenuIcon]()
    let check = MenuIconCheck(
      settling: [.milliseconds(10), .milliseconds(20)],
      recreationDelays: [.milliseconds(10), .milliseconds(15)],
      verificationDelay: .zero,
      sample: { .unverified },
      recreated: { signal },
      reapply: { _ in
        repaired += 1
        signal = false
        return true
      },
      publish: { events.append($0) })

    // No signal and not forced: passive unlocked check does not flip preferences.
    check.checkRecreation(force: false)
    for _ in 0..<100 where events.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, 0)

    // AXVisualSupportAgent recreated its fallback status item (AnyHost -> true).
    events.removeAll()
    signal = true
    check.checkRecreation(force: false)
    for _ in 0..<100 where events.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, 1)
    XCTAssertFalse(signal)

    // Early wake probe catches the recreation signal on the very first pass.
    events.removeAll()
    signal = true
    check.afterWake()
    for _ in 0..<100 where events.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, 2)
    XCTAssertFalse(signal)
  }

  @MainActor
  func testForcedInitialArmingRepairsOnceAndUpgradesPassiveCheck() async throws {
    var repaired = 0
    var events = [MenuIcon]()
    let check = MenuIconCheck(
      recreationDelays: [.milliseconds(15), .milliseconds(15)],
      verificationDelay: .zero,
      sample: { .unverified },
      recreated: { false },
      reapply: { _ in
        repaired += 1
        return true
      },
      publish: { events.append($0) })

    check.checkRecreation(force: false)
    check.checkRecreation(force: true)
    for _ in 0..<100 where events.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(repaired, 1)
  }
}
