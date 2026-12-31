// SPDX-License-Identifier: GPL-3.0-only
import XCTest

final class DiagnosticsTests: XCTestCase {
  private typealias Report = DiagnosticSnapshot
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
  private let session = UUID()
  private let client = Client(id: "private.example.identifier", name: "ShouldNeverAppear.app")

  private func snapshot(
    access: Report.Access = .ready, helper: Report.Helper = .init(count: 0),
    observation: Report.Observation = .unknown, notices: Bool = true,
    review: Bool = false, active: Bool = true, newer: Bool = false, skipped: Int = 0
  ) -> Report {
    let changes = Changes(added: [client.id], session: active ? session : nil)
    let state = Inspection(
      activity: ActivityList(hidden: changes.added, clients: [client], skipped: skipped),
      menu: .hidden, journal: Journal(changes, menuRefreshPending: review))
    return Report(
      version: "0.3.1 (4) · Debug",
      system: .init(majorVersion: 27, minorVersion: 3, patchVersion: 0),
      captured: now, launched: now.addingTimeInterval(-60),
      fileUpdated: now.addingTimeInterval(newer ? -30 : -120), helper: helper,
      access: access, state: state, readAt: now.addingTimeInterval(-10),
      observation: observation, notices: notices)
  }

  func testPendingAndInconclusiveHaveDifferentMeanings() {
    typealias Observation = Report.Observation
    XCTAssertEqual(Observation(icon: .unverified, checking: true, suspended: false), .checking)
    XCTAssertEqual(Observation(icon: .unverified, checking: false, suspended: false), .unknown)
    XCTAssertEqual(Observation(icon: .notDetected, checking: false, suspended: false), .notDetected)
    XCTAssertEqual(Observation(icon: .visible, checking: false, suspended: false), .visible)
    XCTAssertEqual(Observation(icon: .visible, checking: true, suspended: true), .suspended)
    XCTAssertNotEqual(Observation.checking.text, Observation.unknown.text)
    XCTAssertNotEqual(Observation.notDetected.text, Observation.unknown.text)
  }

  func testFileAccessAccountsForStaleStateAndStartup() {
    for (supported, busy, blocked, failed, result, expected) in [
      (false, true, true, true, true, Report.Access.unsupported),
      (true, true, true, true, true, .busy),
      (true, false, true, true, true, .blocked),
      (true, false, false, true, true, .failed),
      (true, false, false, false, false, .missing),
      (true, false, false, false, true, .ready),
    ] {
      XCTAssertEqual(
        Report.Access(
          supported: supported, busy: busy, blocked: blocked,
          failed: failed, hasResult: result), expected)
    }
  }

  func testFailedAndUnavailableChecksNeverPresentStaleResultsAsCurrent() {
    let helper = Report.Helper(count: 1, fromThisBundle: true, matchesSession: true)
    for access in [Report.Access.failed, .blocked, .busy, .missing, .unsupported] {
      let value = snapshot(access: access, helper: helper, observation: .visible).summary
      XCTAssertTrue(value.contains(access.rawValue))
      for old in ["设为隐藏", "可交互", "收起 1 项", "与当前会话匹配", "已开启"] {
        XCTAssertFalse(value.contains(old), old)
      }
    }
  }

  func testMenuPreferenceAndForegroundObservationStaySeparate() {
    let value = snapshot(observation: .visible)
    XCTAssertTrue(value.summary.contains("设为隐藏"))
    XCTAssertTrue(value.summary.contains("系统图标仍可交互"))
    XCTAssertTrue(value.settings.contains { $0.attention && $0.value.contains("可交互") })
    XCTAssertFalse(snapshot(observation: .notDetected).summary.contains("已隐藏"))
  }

  func testProcessDoesNotProveSessionOrDelivery() {
    let unconfirmed = snapshot(helper: .init(count: 1, fromThisBundle: true)).summary
    XCTAssertTrue(unconfirmed.contains("运行中"))
    XCTAssertTrue(unconfirmed.contains("无法确认匹配"))
    XCTAssertFalse(unconfirmed.contains("已开启"))
    XCTAssertTrue(snapshot().summary.contains("已暂停"))
    XCTAssertTrue(snapshot(active: false).summary.contains("当前未启用"))
    XCTAssertTrue(snapshot(notices: false).summary.contains("已关闭"))
  }

  func testConfirmedSessionAndPendingReview() {
    let helper = Report.Helper(count: 1, fromThisBundle: true, matchesSession: true)
    let good = snapshot(helper: helper).summary
    XCTAssertTrue(good.contains("与当前会话匹配"))
    XCTAssertTrue(good.contains("已开启"))
    let pending = snapshot(helper: helper, review: true).summary
    XCTAssertTrue(pending.contains("待核对的更改"))
    XCTAssertFalse(pending.contains("已开启"))
    XCTAssertFalse(pending.contains("与当前会话匹配"))
    XCTAssertFalse(snapshot(helper: helper, active: false).summary.contains("与当前会话匹配"))
  }

  func testVersionAloneNeverIdentifiesAnAppCopy() {
    let first = snapshot(helper: .init(count: 1, fromThisBundle: true))
    let second = snapshot(helper: .init(count: 1, fromThisBundle: false))
    XCTAssertEqual(first.version, second.version)
    XCTAssertTrue(first.summary.contains("来自本 App"))
    XCTAssertTrue(second.summary.contains("来自另一份 App"))
    XCTAssertEqual(Report.Helper(count: 1).source, .unknown)
    XCTAssertEqual(Report.Helper(count: 2, fromThisBundle: true).source, .unknown)
    XCTAssertFalse(snapshot(helper: .init(count: 2, matchesSession: true)).summary.contains("已开启"))
  }

  func testLaunchPredatingFileUpdateIsFlagged() {
    let helper = Report.Helper(
      count: 1, launched: now.addingTimeInterval(-2),
      fromThisBundle: true, fileUpdated: now)
    XCTAssertEqual(helper.source, .updated)
    let result = snapshot(helper: helper, newer: true)
    XCTAssertEqual(result.runtime.filter(\.attention).filter { $0.value.contains("更新") }.count, 2)
    XCTAssertFalse(snapshot().summary.contains("启动后有更新"))
  }

  func testMatchingSessionDoesNotEstablishHelperVersion() {
    for helper in [
      Report.Helper(count: 1, fromThisBundle: false, matchesSession: true),
      Report.Helper(count: 1, matchesSession: true),
      Report.Helper(
        count: 1, launched: now.addingTimeInterval(-120), fromThisBundle: true,
        fileUpdated: now, matchesSession: true),
    ] {
      let value = snapshot(helper: helper).summary
      XCTAssertTrue(value.contains("与当前会话匹配"))
      XCTAssertTrue(value.contains("助手版本待确认"))
      XCTAssertFalse(value.contains("已开启"))
    }
  }

  func testBeforeAuthorizationDoesNotInventSettingsOrDates() {
    let result = Report(
      version: "0.3.1 (4) · Release",
      system: .init(majorVersion: 27, minorVersion: 3, patchVersion: 1),
      captured: now, launched: nil, fileUpdated: nil, helper: .init(count: 0), access: .missing,
      state: nil, readAt: nil, observation: .unknown, notices: true)
    XCTAssertEqual(result.system, "macOS 27.3.1")
    XCTAssertEqual(snapshot().system, "macOS 27.3")
    XCTAssertTrue(result.summary.contains("待授权"))
    XCTAssertTrue(result.summary.contains("无本次结果"))
    XCTAssertFalse(result.summary.contains("暂无活跃来源"))
    XCTAssertFalse(result.settings.contains { $0.value.contains(Report.time(now)) })
  }

  func testSummaryUsesOnlyDisplayedAggregatesAndDistinctDates() {
    let value = snapshot(skipped: 2).summary
    for allowed in [
      "收起 1 项", "未识别 2 项", Report.time(now), Report.time(now.addingTimeInterval(-10)),
    ] {
      XCTAssertTrue(value.contains(allowed))
    }
    for privateField in [
      client.id, client.name, session.uuidString, "/Users/", "bookmark", "monitor.lock",
    ] {
      XCTAssertFalse(value.contains(privateField))
    }
  }
}
