// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import XCTest

// Drive the compiled Objective-C observer with private in-process centers.
// No system notifications are sent and no preferences or permissions are changed.
@MainActor final class FusionTests: XCTestCase {
  private let workspace = NotificationCenter()
  private let distributed = NotificationCenter()
  private var locked = false
  private var transitions = [Bool]()

  private func start() -> DisplayLifecycle {
    DisplayLifecycle(
      workspace: workspace, distributed: distributed,
      locked: { [unowned self] in self.locked },
      changed: { [unowned self] in self.transitions.append($0) })
  }

  private func ws(_ name: Notification.Name) { workspace.post(name: name, object: nil) }
  private func signal(_ name: String) {
    distributed.post(name: Notification.Name(name), object: nil)
  }

  func testDarkWakeWhileLockedDoesNotResumeTheDisplay() async {
    let life = start()
    defer { life.stop() }
    locked = true
    signal("com.apple.screenIsLocked")
    ws(NSWorkspace.screensDidSleepNotification)
    ws(NSWorkspace.willSleepNotification)
    for _ in 0..<30 { ws(NSWorkspace.didWakeNotification) }
    ws(NSWorkspace.screensDidWakeNotification)
    XCTAssertEqual(transitions, [true])
    locked = false
    for _ in 0..<10 { signal("com.apple.screenIsUnlocked") }
    XCTAssertEqual(transitions, [true, false])
    XCTAssertFalse(life.suspended)
  }

  func testSaverAndSwitchUserRequireBothResumeEvents() async {
    let life = start()
    defer { life.stop() }
    signal("com.apple.screensaver.didstart")
    ws(NSWorkspace.sessionDidResignActiveNotification)
    signal("com.apple.screensaver.didstop")
    XCTAssertTrue(life.suspended)
    ws(NSWorkspace.sessionDidBecomeActiveNotification)
    XCTAssertEqual(transitions, [true, false])
  }

  func testUnlockBeforeTheSessionDictionaryCatchesUp() async throws {
    locked = true
    let life = start()
    defer { life.stop() }
    XCTAssertTrue(life.suspended)
    signal("com.apple.screenIsUnlocked")
    XCTAssertTrue(transitions.isEmpty)
    locked = false
    for _ in 0..<50 where life.suspended { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(transitions, [false])
  }

  func testUnlockWithoutPriorLockEventStillWaitsForSession() async throws {
    let life = start()
    defer { life.stop() }
    locked = true
    // The lock broadcast can be missed while this process is suspended.
    signal("com.apple.screenIsUnlocked")
    XCTAssertTrue(life.suspended)
    XCTAssertEqual(transitions, [true])
    locked = false
    for _ in 0..<50 where life.suspended { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(transitions, [true, false])
  }

  func testNewLockCancelsOldUnlockResult() async throws {
    let life = start()
    defer { life.stop() }
    locked = true
    signal("com.apple.screenIsLocked")
    signal("com.apple.screenIsUnlocked")
    signal("com.apple.screenIsLocked")
    locked = false
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(transitions, [true])
    ws(NSWorkspace.sessionDidBecomeActiveNotification)
    XCTAssertEqual(transitions, [true, false])
  }

  func testEarlyUnlockDoesNotOverrideScreenSleep() async {
    let life = start()
    defer { life.stop() }
    locked = true
    signal("com.apple.screenIsLocked")
    ws(NSWorkspace.screensDidSleepNotification)
    locked = false
    signal("com.apple.screenIsUnlocked")
    XCTAssertTrue(life.suspended)
    ws(NSWorkspace.screensDidWakeNotification)
    XCTAssertEqual(transitions, [true, false])
  }

  func testWakeWithoutPriorSleepStillSignalsUnlockedSession() async {
    var hints = 0
    let life = DisplayLifecycle(
      workspace: workspace, distributed: distributed,
      locked: { self.locked }, resumeHint: { hints += 1 }, changed: { self.transitions.append($0) })
    defer { life.stop() }
    ws(NSWorkspace.didWakeNotification)
    XCTAssertEqual(hints, 1)
    XCTAssertTrue(transitions.isEmpty)
    locked = true
    ws(NSWorkspace.screensDidWakeNotification)
    XCTAssertEqual(hints, 1)
    XCTAssertEqual(transitions, [true])
  }

  func testStopRemovesAllObserversAndCancelsPendingRecheck() async throws {
    let life = start()
    locked = true
    signal("com.apple.screenIsLocked")
    signal("com.apple.screenIsUnlocked")
    life.stop()
    life.stop()
    locked = false
    ws(NSWorkspace.screensDidWakeNotification)
    signal("com.apple.screenIsUnlocked")
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(transitions, [true])
  }

  func testRealObserverRegistersAndReleasesWithoutPosting() async {
    weak var witness: DisplayLifecycle?
    autoreleasepool {
      let life = DisplayLifecycle { _ in }
      witness = life
      life.stop()
    }
    XCTAssertNil(witness)
  }

  func testBridgeDistinguishesNoEvidenceFromNegativeEvidence() async {
    XCTAssertEqual(MenuIcon(BPMenuObservation.visible), .visible)
    XCTAssertEqual(MenuIcon(BPMenuObservation.notDetected), .notDetected)
    XCTAssertEqual(MenuIcon(BPMenuObservation.unverified), .unverified)
    XCTAssertEqual(MenuIcon(BPClassifyOtherMenuRole("AXWindow", false)), .unverified)
    XCTAssertEqual(MenuIcon(BPClassifyOtherMenuRole(nil, true)), .unverified)
  }

  func testCoalesceOnlyIdenticalCaptionsInTheSameBatch() async {
    let a = Client(id: "test.a", name: "A")
    let b = Client(id: "test.b", name: "B")
    let c = Client(id: "test.c", name: "C")
    let pending = Client(id: "test.d", name: "D")
    let groups = NoticeGroup.make([a, b, c, a, pending], visible: [pending.id]) {
      $0 == b ? "已访问 Finder" : "正在访问键盘和鼠标"
    }
    XCTAssertEqual(
      groups,
      [
        NoticeGroup(detail: "正在访问键盘和鼠标", clients: [a, c]),
        NoticeGroup(detail: "已访问 Finder", clients: [b]),
      ])
    XCTAssertTrue(NoticeGroup.make([a], visible: [a.id]) { _ in "再次通知" }.isEmpty)
    XCTAssertEqual(NoticeGroup.make([a], visible: []) { _ in "再次通知" }.count, 1)
  }

  func testLongGroupSplitsAtAppBoundariesWithoutLosingNames() async {
    let clients = ["甲", "乙", "丙", "丁", "戊"].map { Client(id: "app." + $0, name: $0) }
    let groups = NoticeGroup.make(clients + clients, visible: [], fits: { $0.count <= 3 }) {
      _ in "已访问 Finder"
    }
    XCTAssertEqual(groups.map(\.title), ["甲、乙", "丙、丁", "戊"])
    XCTAssertEqual(groups.flatMap(\.clients), clients)
  }
}
