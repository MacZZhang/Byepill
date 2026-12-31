import XCTest

private func encode(_ object: Any) throws -> Data {
  try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
}

// Each test owns a private instance. Mutations outside Engine occur between awaited calls.
private final class Fake: Preferences, @unchecked Sendable {
  var ids: [String]?
  var clients: [Client]
  var icon: MenuValue
  var writes = 0
  var waitReads = 0
  var delayAfterWrite = 0
  var denyMenu = false
  var deniedMenuValue: MenuValue?
  var menuWrites = [MenuValue]()
  var onMenuWrite: ((MenuValue) -> Void)?
  var registerMenu = false
  var skipped = 0
  var signalStates = [Bool]()

  init(_ ids: [String]? = [], count: Int = 1, menu: MenuValue = .allowed) {
    self.ids = ids
    clients = (0..<count).map { Client(id: "test.app.\($0)", name: "App \($0)") }
    icon = menu
  }
  func activity() throws -> ActivityList {
    if waitReads > 0 {
      waitReads -= 1
      throw PreferenceError.unsynced
    }
    return ActivityList(hidden: ids, clients: clients, skipped: skipped)
  }
  func menu() throws -> MenuDocument {
    if icon == .absent { return try MenuDocument(nil) }
    var record: [String: Any] = ["untouched": "value"]
    if icon != .systemDefault { record["isAllowed"] = icon == .allowed }
    return try MenuDocument(encode([MenuDocument.location, record]))
  }
  func writeActivity(_ value: [String]?, expected: ActivityList) throws {
    guard ids == expected.hidden else { throw PreferenceError.conflict }
    writes += 1
    ids = value
    waitReads = delayAfterWrite
    if registerMenu && icon == .absent { icon = .allowed }
  }
  func writeMenu(_ value: MenuValue, expected: MenuDocument) throws {
    guard !denyMenu, deniedMenuValue != value else { throw PreferenceError.denied }
    guard icon == expected.value else { throw PreferenceError.conflict }
    writes += 1
    icon = value
    menuWrites.append(value)
    onMenuWrite?(value)
  }
  func resetMenuExtraSignal(clear: Bool) {
    signalStates.append(clear)
  }
}

final class EngineTests: XCTestCase {
  private let records = RecordStore(
    directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: records.directory.path) {
      try FileManager.default.removeItem(at: records.directory)
    }
  }
  private func make(_ store: Fake, blocked: Bool = false) -> Engine {
    Engine(store: store, records: records, attempts: 4, wait: 1, blocked: { blocked })
  }

  func testElevenPlusSixRestoreAfterRestart() async throws {
    let old = (0..<11).map { "test.app.\($0)" }
    let fake = Fake(old, count: 17)
    let engine = make(fake)
    let start = try await engine.inspect()
    let hidden = try await engine.hide(expected: start)
    XCTAssertTrue(hidden.hidden)
    XCTAssertEqual(hidden.journal.saved.added.count, 6)
    XCTAssertEqual(fake.ids?.count, 17)
    do {
      _ = try await engine.hide(expected: hidden)
      XCTFail("Duplicate hide")
    } catch PreferenceError.conflict {}
    let restarted = make(fake)
    let restored = try await restarted.restore(expected: hidden.journal)
    XCTAssertEqual(restored, start)
    _ = try await restarted.restore(expected: restored.journal)
    XCTAssertEqual(fake.writes, 4)
  }

  func testRestoreNilAndMenuDefault() async throws {
    let fake = Fake(nil, menu: .systemDefault)
    let engine = make(fake)
    let before = try await engine.inspect()
    let hidden = try await engine.hide(expected: before)
    let restored = try await engine.restore(expected: hidden.journal)
    XCTAssertNil(restored.activity.hidden)
    XCTAssertEqual(restored.menu, .systemDefault)
  }

  func testExternalChangesWinAndOriginalOrderSurvives() async throws {
    let fake = Fake(["test.preexisting", "test.second"], count: 2)
    let engine = make(fake)
    let before = try await engine.inspect()
    let hidden = try await engine.hide(expected: before)
    fake.ids = ["test.later", "test.second", "test.app.1"]
    fake.icon = .systemDefault
    let restored = try await engine.restore(expected: hidden.journal)
    XCTAssertEqual(restored.activity.ids, ["test.later", "test.second"])
    XCTAssertEqual(restored.menu, .systemDefault)
  }

  func testNoRepeatWritesDuringDelayedSync() async throws {
    let fake = Fake()
    fake.delayAfterWrite = 3
    let engine = make(fake)
    let before = try await engine.inspect()
    let hidden = try await engine.hide(expected: before)
    XCTAssertTrue(hidden.hidden)
    XCTAssertEqual(fake.writes, 2)
  }

  func testInterruptedWriteRequiresReview() async throws {
    let fake = Fake()
    fake.delayAfterWrite = 10
    let engine = make(fake)
    let before = try await engine.inspect()
    do {
      _ = try await engine.hide(expected: before)
      XCTFail()
    } catch PreferenceError.unsynced {}
    fake.delayAfterWrite = 0
    fake.waitReads = 0
    let second = make(fake)
    let pending = try await second.inspect()
    XCTAssertTrue(pending.journal.needsReview)
    do {
      _ = try await second.restore(expected: pending.journal)
      XCTFail()
    } catch PreferenceError.conflict {}
    XCTAssertEqual(fake.writes, 1)
    let restored = try await second.restore(expected: pending.journal, reviewed: pending.journal)
    XCTAssertEqual(restored, before)
  }

  func testAbsentMenuInsertsAndCleanlyRemovesRecordOnRestore() async throws {
    let fake = Fake(menu: .absent)
    let engine = make(fake)
    let before = try await engine.inspect()
    XCTAssertTrue(before.canHide)
    let hidden = try await engine.hide(expected: before)
    XCTAssertTrue(hidden.hidden)
    XCTAssertEqual(hidden.journal.saved.originalMenu, .absent)
    XCTAssertEqual(fake.icon, .hidden)
    let restored = try await engine.restore(expected: hidden.journal)
    XCTAssertEqual(restored, before)
    XCTAssertEqual(fake.icon, .absent)
  }

  func testMenuAppearsAfterActivity() async throws {
    let fake = Fake(menu: .absent)
    fake.registerMenu = true
    let engine = make(fake)
    let before = try await engine.inspect()
    let hidden = try await engine.hide(expected: before)
    XCTAssertTrue(hidden.hidden)
    XCTAssertEqual(hidden.journal.saved.originalMenu, .allowed)
  }

  func testScopeAndExistingHiddenMenu() async throws {
    let fake = Fake(["test.old"], count: 3, menu: .hidden)
    let engine = make(fake)
    let before = try await engine.inspect()
    let partial = try await engine.hide(expected: before, only: ["test.app.1"])
    XCTAssertEqual(fake.ids, ["test.old", "test.app.1"])
    XCTAssertFalse(partial.hidden)
    XCTAssertNil(partial.journal.saved.originalMenu)
    _ = try await engine.restore(expected: partial.journal)
    XCTAssertEqual(fake.writes, 2)
    XCTAssertEqual(fake.icon, .hidden)
  }

  func testDeniedMenuLeavesReversibleDelta() async throws {
    let fake = Fake()
    fake.denyMenu = true
    let engine = make(fake)
    let before = try await engine.inspect()
    do {
      _ = try await engine.hide(expected: before)
      XCTFail()
    } catch PreferenceError.denied {}
    let pending = try records.read()
    XCTAssertNil(pending.proposed)
    XCTAssertNil(pending.saved.originalMenu)
    XCTAssertEqual(pending.saved.added, ["test.app.0"])
    let restored = try await engine.restore(expected: pending)
    XCTAssertEqual(restored, before)
  }

  func testStalePreviewAndOtherManagerBlockWrites() async throws {
    let fake = Fake()
    let engine = make(fake)
    let before = try await engine.inspect()
    fake.ids = ["other.app"]
    do {
      _ = try await engine.hide(expected: before)
      XCTFail()
    } catch PreferenceError.conflict {}
    let current = try await engine.inspect()
    do {
      _ = try await make(fake, blocked: true).hide(expected: current)
      XCTFail()
    } catch is Failure {}
    XCTAssertEqual(fake.writes, 0)
  }

  func testCorruptJournalAndConcurrentLockFailClosed() async throws {
    let fake = Fake()
    let engine = make(fake)
    let lock = try records.lock()
    XCTAssertThrowsError(try records.lock())
    close(lock)
    try Data("{}".utf8).write(to: records.directory.appendingPathComponent("undo.json"))
    do {
      _ = try await engine.inspect()
      XCTFail()
    } catch PreferenceError.corrupt {}
    XCTAssertEqual(fake.writes, 0)
  }

  func testPendingJournalCannotBeMisreadByOlderBuilds() throws {
    // The original v1 reader ignores extra JSON fields and checks only
    // version and proposed. It must reject the new interrupted state.
    struct LegacyHeader: Decodable {
      let version: Int
      let proposed: Changes?
    }
    try Paths.prepare(records.directory)
    let file = records.directory.appendingPathComponent("undo.json")
    let changes = Changes(session: UUID())
    let pending = Journal(changes, menuRefreshPending: true)
    try records.save(pending)
    let bytes = try Data(contentsOf: file)
    let legacy = try JSONDecoder().decode(LegacyHeader.self, from: bytes)
    XCTAssertFalse(legacy.version == 1 && legacy.proposed == nil)
    XCTAssertEqual(try records.read(), pending)
    XCTAssertTrue(try records.read().needsReview)
    try records.save(Journal(changes))
    XCTAssertEqual(try records.read().version, 1)
  }

  func testPendingV1StillRequiresReviewAndInvalidRecordsArePreserved() throws {
    try Paths.prepare(records.directory)
    let file = records.directory.appendingPathComponent("undo.json")
    let legacy = Data(#"{"version":1,"saved":{"session":"03AE99A9-661A-44EA-BDBA-81C691003EB5","added":[],"missingKey":false},"menuRefreshPending":true}"#.utf8)
    try legacy.write(to: file)
    let recovered = try records.read()
    XCTAssertTrue(recovered.needsReview)
    XCTAssertEqual(recovered.version, 2)
    XCTAssertEqual(try Data(contentsOf: file), legacy)
    for text in [
      #"{"version":2,"saved":{"added":[],"missingKey":false}}"#,
      #"{"version":2,"saved":{"added":[],"missingKey":false},"menuRefreshPending":true}"#,
      #"{"version":99,"saved":{"added":[],"missingKey":false}}"#,
    ] {
      let bytes = Data(text.utf8)
      try bytes.write(to: file)
      XCTAssertThrowsError(try records.read()) { XCTAssertEqual($0 as? PreferenceError, .corrupt) }
      XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
  }

  func testInvalidSaveDoesNotReplaceReviewRecord() throws {
    try Paths.prepare(records.directory)
    let previous = Journal(Changes(added: ["test.one"], session: UUID()), menuRefreshPending: true)
    try records.save(previous)
    let invalid = Journal(Changes(), menuRefreshPending: true)
    XCTAssertThrowsError(try records.save(invalid)) { XCTAssertEqual($0 as? PreferenceError, .corrupt) }
    XCTAssertEqual(try records.read(), previous)
  }

  func testDanglingUndoLinkIsNotAnEmptyJournal() throws {
    try Paths.prepare(records.directory)
    let file = records.directory.appendingPathComponent("undo.json")
    try FileManager.default.createSymbolicLink(
      at: file, withDestinationURL: records.directory.appendingPathComponent("missing.json"))
    XCTAssertThrowsError(try records.read()) { XCTAssertEqual($0 as? PreferenceError, .corrupt) }
  }

  func testClearingJournalNeverDeletesADirectory() throws {
    try Paths.prepare(records.directory)
    let folder = records.directory.appendingPathComponent("undo.json", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("unrelated")
    let bytes = Data("untouched".utf8)
    try bytes.write(to: file)
    XCTAssertThrowsError(try records.save(Journal()))
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  func testReviewApprovalIsBoundToTheExactDisplayedJournal() async throws {
    try Paths.prepare(records.directory)
    let fake = Fake(["test.app.0", "test.app.1"])
    let engine = make(fake)
    let first = Changes(added: ["test.app.0"], session: UUID())
    let reviewed = Journal(first, proposed: Changes())
    var changed = first
    changed.added.append("test.app.1")
    // A fresh inspection does not authorize a different list in the same session,
    // nor does a stale review authorize a later, already settled operation.
    for updated in [Journal(changed, proposed: Changes()), Journal(changed)] {
      try records.save(updated)
      do {
        _ = try await engine.restore(expected: updated, reviewed: reviewed)
        XCTFail("The approved snapshot changed")
      } catch PreferenceError.conflict {}
      XCTAssertEqual(try records.read(), updated)
      XCTAssertEqual(fake.writes, 0)
    }
  }

  func testReviewedRecoveryDoesNotLeaveAResumableSessionOnFailure() async throws {
    try Paths.prepare(records.directory)
    let fake = Fake(["test.app.0"], menu: .allowed)
    let changes = Changes(added: ["test.app.0"], originalMenu: .allowed, session: UUID())
    let pending = Journal(changes, menuRefreshPending: true)
    try records.save(pending)
    fake.waitReads = 10
    do {
      _ = try await make(fake).restore(expected: pending, reviewed: pending)
      XCTFail("The activity read should time out")
    } catch PreferenceError.unsynced {}
    let remaining = try records.read()
    XCTAssertNil(remaining.saved.session)
    XCTAssertFalse(remaining.needsReview)
    XCTAssertEqual(remaining.saved.added, changes.added)
    XCTAssertEqual(fake.writes, 0)
    fake.waitReads = 0
    let restored = try await make(fake).restore(expected: remaining)
    XCTAssertEqual(restored.journal, Journal())
    XCTAssertEqual(fake.ids, [])
  }

  func testLocalBookmarkRemovalNeverFollowsLinksAndIsIdempotent() throws {
    try Paths.prepare(records.directory)
    let other = records.directory.appendingPathComponent("unrelated")
    let link = records.directory.appendingPathComponent("control.bookmark")
    let original = Data("preserved".utf8)
    try original.write(to: other)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
    try Paths.removeLocalFile(link)
    try Paths.removeLocalFile(link)
    XCTAssertFalse(FileManager.default.fileExists(atPath: link.path))
    XCTAssertEqual(try Data(contentsOf: other), original)
  }

  func testLockRejectsHardLinkToAnotherUserFile() throws {
    try Paths.prepare(records.directory)
    let other = records.directory.appendingPathComponent("unrelated")
    try Data().write(to: other)
    try FileManager.default.linkItem(at: other, to: records.directory.appendingPathComponent("changes.lock"))
    XCTAssertThrowsError(try records.lock()) { XCTAssertEqual($0 as? PreferenceError, .denied) }
  }

  func testOnlyCorrectMenuPairChanges() throws {
    let other = ["bundle": ["_0": "test.other"]]
    let items: [Any] = [other, ["isAllowed": true], MenuDocument.location, ["another": 12]]
    let before = try MenuDocument(encode(items))
    let hidden = try MenuDocument(before.changing(to: .hidden))
    XCTAssertEqual(hidden.value, .hidden)
    let after =
      try PropertyListSerialization.propertyList(
        from: XCTUnwrap(hidden.changing(to: .systemDefault)), format: nil) as? NSArray
    XCTAssertTrue(after?.isEqual(to: items) == true)

    // Inserting into an empty / unrelated trackedApplications document and removing back.
    let withoutAX: [Any] = [other, ["isAllowed": true]]
    let absentDoc = try MenuDocument(encode(withoutAX))
    XCTAssertEqual(absentDoc.value, .absent)
    let inserted = try MenuDocument(absentDoc.changing(to: .hidden))
    XCTAssertEqual(inserted.value, .hidden)
    let removedData = try XCTUnwrap(inserted.changing(to: .absent))
    let removedArr =
      try PropertyListSerialization.propertyList(from: removedData, format: nil) as? NSArray
    XCTAssertTrue(removedArr?.isEqual(to: withoutAX) == true)
    XCTAssertNil(try MenuDocument(try MenuDocument(nil).changing(to: .hidden)).changing(to: .absent))

    XCTAssertThrowsError(try MenuDocument(encode(items + items)))
    XCTAssertThrowsError(try MenuDocument(encode([MenuDocument.location, ["isAllowed": 1]])))
    XCTAssertThrowsError(try MenuDocument(encode([other])))
    XCTAssertThrowsError(try MenuDocument(Data([2, 1])))
  }

  func testDecodeFiltersUnknownAndDuplicateClients() throws {
    let entries = ["bundle:test.good", "bundle:test.good", "path:/bin/test", "bundle:bad name"].map
    { ["client": ["identityKey": $0]] }
    let result = try ActivityList.decode(list: [], use: encode(["clients": entries]))
    XCTAssertEqual(result.visible.map(\.id), ["test.good"])
    XCTAssertEqual(result.skipped, 2)
    XCTAssertThrowsError(try ActivityList.decode(list: [true], use: nil))
    XCTAssertThrowsError(try ActivityList.decode(list: nil, use: Data()))
  }
}

extension EngineTests {
  func testWakeReappliesHiddenMenuWithoutChangingActivityOrUndo() async throws {
    let fake = Fake(nil, menu: .systemDefault)
    let engine = make(fake)
    let before = try await engine.inspect()
    let hidden = try await engine.hide(expected: before)
    let current = try await engine.beginSession(expected: hidden.journal)
    let session = try XCTUnwrap(current.journal.saved.session)

    let reapplied = try await engine.reapplyHiddenMenu(
      session: session, requireActiveSource: true, dwell: .zero, isLocked: { false })
    XCTAssertTrue(reapplied)
    XCTAssertEqual(fake.menuWrites, [.hidden, .allowed, .hidden])
    let afterWake = try await engine.inspect()
    XCTAssertEqual(afterWake, current)
    let restored = try await engine.restore(expected: current.journal)
    XCTAssertEqual(restored, before)
  }

  func testWakeSkipsUnsafeOrUnnecessaryTransitions() async throws {
    let fake = Fake([], count: 0, menu: .hidden)
    let engine = make(fake)
    let current = try await engine.beginSession(expected: Journal())
    let session = try XCTUnwrap(current.journal.saved.session)
    func reapply(_ engine: Engine, id: UUID, requireSource: Bool = false, locked: Bool = false)
      async throws -> Bool
    {
      try await engine.reapplyHiddenMenu(
        session: id, requireActiveSource: requireSource, dwell: .zero, isLocked: { locked })
    }
    let noSource = try await reapply(engine, id: session, requireSource: true)
    let stale = try await reapply(engine, id: UUID())
    let locked = try await reapply(engine, id: session, locked: true)
    let blocked = try await reapply(make(fake, blocked: true), id: session)
    fake.clients = [Client(id: "test.visible", name: "Visible")]
    let visible = try await reapply(engine, id: session)
    fake.ids = fake.clients.map(\.id)
    fake.icon = .allowed
    let userAllowed = try await reapply(engine, id: session)
    XCTAssertFalse(noSource || stale || locked || blocked || visible || userAllowed)
    XCTAssertTrue(fake.menuWrites.isEmpty)
    XCTAssertEqual(try records.read(), current.journal)
  }

  func testSleepOrQuitDuringMenuRefreshStillCompletesTheTransition() async throws {
    let fake = Fake([], count: 0, menu: .hidden)
    let engine = make(fake)
    let current = try await engine.beginSession(expected: Journal())
    let session = try XCTUnwrap(current.journal.saved.session)
    let temporaryWrite = expectation(description: "temporary menu value written")
    fake.onMenuWrite = { if $0 == .allowed { temporaryWrite.fulfill() } }
    let refresh = Task {
      try await engine.reapplyHiddenMenu(
        session: session, requireActiveSource: false, dwell: .seconds(30), isLocked: { false })
    }
    await fulfillment(of: [temporaryWrite], timeout: 2)
    refresh.cancel()
    let reapplied = try await refresh.value
    XCTAssertTrue(reapplied)
    XCTAssertEqual(fake.menuWrites, [.allowed, .hidden])
    XCTAssertEqual(try records.read(), current.journal)
  }

  func testMenuRefreshPreservesAnExternalChangeDuringTheTransition() async throws {
    let fake = Fake([], count: 0, menu: .hidden)
    let engine = make(fake)
    let current = try await engine.beginSession(expected: Journal())
    let session = try XCTUnwrap(current.journal.saved.session)
    fake.onMenuWrite = { [weak fake] value in
      if value == .allowed { fake?.icon = .systemDefault }
    }
    let reapplied = try await engine.reapplyHiddenMenu(
      session: session, requireActiveSource: false, dwell: .zero, isLocked: { false })
    XCTAssertFalse(reapplied)
    XCTAssertEqual(fake.menuWrites, [.allowed])
    XCTAssertEqual(fake.icon, .systemDefault)
    XCTAssertEqual(try records.read(), current.journal)
  }

  func testInterruptedMenuRefreshCanRestoreBothOwnedAndPreexistingValues() async throws {
    for original in [MenuValue.systemDefault, .hidden] {
      let fake = Fake([], count: 0, menu: original)
      let engine = make(fake)
      let initial = try await engine.inspect()
      let hidden = original == .hidden ? initial : try await engine.hide(expected: initial)
      let current = try await engine.beginSession(expected: hidden.journal)
      let session = try XCTUnwrap(current.journal.saved.session)
      fake.deniedMenuValue = .hidden
      do {
        _ = try await engine.reapplyHiddenMenu(
          session: session, requireActiveSource: false, dwell: .zero, isLocked: { false })
        XCTFail("Expected the second write to fail")
      } catch PreferenceError.denied {}
      XCTAssertEqual(fake.icon, .allowed)
      let interrupted = try records.read()
      XCTAssertTrue(interrupted.needsReview)
      XCTAssertEqual(interrupted.saved, current.journal.saved)
      do {
        _ = try await engine.restore(expected: interrupted)
        XCTFail("Expected review of the temporary value")
      } catch PreferenceError.conflict {}
      fake.deniedMenuValue = nil
      let restored = try await make(fake).restore(expected: interrupted, reviewed: interrupted)
      XCTAssertEqual(restored, initial)
    }
  }

  func testAccumulateTwoNewAppsAndRestoreTogether() async throws {
    let fake = Fake(["outside.old"])
    let engine = make(fake)
    let initial = try await engine.inspect()
    let base = try await engine.hide(expected: initial)
    let first = try await engine.beginSession(expected: base.journal)
    let second = Client(id: "test.two", name: "Two")
    let third = Client(id: "test.three", name: "Three")
    fake.clients += [second, third]
    let changes = try await engine.includeSources([second], expected: first.journal)
    XCTAssertEqual(changes.visible, [third])
    let added = try records.read()
    XCTAssertEqual(added.saved.added, ["test.app.0", "test.two"])
    XCTAssertEqual(added.saved.originalMenu, .allowed)
    do {
      _ = try await engine.includeSources([third], expected: first.journal)
      XCTFail()
    } catch PreferenceError.conflict {}
    _ = try await engine.includeSources([third], expected: added)
    fake.ids?.append("external.later")
    let reset = try await make(fake).restore(expected: records.read())
    XCTAssertEqual(reset.activity.ids, ["outside.old", "external.later"])
    XCTAssertEqual(reset.menu, .allowed)
    XCTAssertFalse(reset.canRestore)
  }

  func testStaleSessionCannotChangeAnotherAppOrResurrectRestoredState() async throws {
    let fake = Fake()
    let engine = make(fake)
    let base = try await engine.hide(expected: engine.inspect())
    let first = try await engine.beginSession(expected: base.journal)
    let writes = fake.writes
    let wrong = Client(id: "test.gone", name: "Gone")
    do {
      _ = try await engine.includeSources([wrong], expected: first.journal)
      XCTFail()
    } catch PreferenceError.conflict {}
    XCTAssertEqual(writes, fake.writes)
    _ = try await engine.restore(expected: first.journal)
    fake.clients.append(wrong)
    do {
      _ = try await engine.includeSources([wrong], expected: first.journal)
      XCTFail()
    } catch PreferenceError.conflict {}
    XCTAssertEqual(fake.ids, [])
    XCTAssertEqual(try records.read(), Journal())
  }

  func testInterruptedAppendRetainsBothEntriesForReview() async throws {
    let fake = Fake(nil)
    let engine = make(fake)
    let base = try await engine.hide(expected: engine.inspect())
    let first = try await engine.beginSession(expected: base.journal)
    let client = Client(id: "test.new", name: "New")
    fake.clients.append(client)
    fake.delayAfterWrite = 6
    do {
      _ = try await engine.includeSources([client], expected: first.journal)
      XCTFail()
    } catch PreferenceError.unsynced {}
    let record = try records.read()
    XCTAssertTrue(record.needsReview)
    XCTAssertEqual(record.uncertain.added, ["test.app.0", "test.new"])
    fake.delayAfterWrite = 0
    fake.waitReads = 0
    let end = try await engine.restore(expected: record, reviewed: record)
    XCTAssertNil(end.activity.hidden)
    XCTAssertEqual(end.menu, .allowed)
  }

  func testExplicitUserDisplayChangeIsPreserved() {
    let a = Client(id: "app.one", name: "One")
    let b = Client(id: "app.two", name: "Two")
    var sources = SessionSources()
    XCTAssertTrue(sources.candidates(ActivityList(hidden: [a.id], clients: [a])).isEmpty)
    XCTAssertEqual(sources.candidates(ActivityList(hidden: [], clients: [a, b])), [b])
    XCTAssertTrue(sources.candidates(ActivityList(hidden: [b.id], clients: [a, b])).isEmpty)
  }
  func testMigrationDoesNotOptInWithoutUserAction() throws {
    let json =
      #"{"saved":{"added":["example.a"],"missingKey":false,"originalMenu":"allowed"},"version":1}"#
    let old = try JSONDecoder().decode(Journal.self, from: Data(json.utf8))
    XCTAssertNil(old.saved.session)
    XCTAssertEqual(old.saved.originalMenu, .allowed)
    let next = Client(id: "test.new", name: "New")
    let state = Inspection(
      activity: ActivityList(hidden: old.saved.added, clients: [next]), menu: .hidden, journal: old)
    let button = Presentation.make(
      supported: true, busy: nil, blocked: false, state: state, failed: false)
    XCTAssertEqual(button.action, .resume)
  }
  func testMultipleSourcesInOneChangeAndIdempotentUndo() async throws {
    let fake = Fake(["app.previous"], count: 0, menu: .hidden)
    let engine = make(fake)
    let session = try await engine.beginSession(expected: Journal())
    let a = Client(id: "app.a", name: "A")
    let b = Client(id: "app.b", name: "B")
    fake.clients = [a, b]
    _ = try await engine.includeSources([a, b], expected: session.journal)
    XCTAssertEqual(fake.writes, 1)
    let current = try records.read()
    XCTAssertEqual(current.saved.added, [a.id, b.id])
    let result = try await engine.restore(expected: current)
    XCTAssertEqual(result.activity.ids, ["app.previous"])
    XCTAssertEqual(fake.writes, 2)
    XCTAssertFalse(result.canRestore)
    XCTAssertEqual(result.menu, .hidden)
  }
  func testSingleSelectionIsNotGlobal() async throws {
    let fake = Fake([], count: 2)
    let engine = make(fake)
    let first = try await engine.hide(expected: engine.inspect(), only: ["test.app.0"])
    do {
      _ = try await engine.includeSources([fake.clients[1]], expected: first.journal)
      XCTFail()
    } catch PreferenceError.conflict {}
    XCTAssertEqual(fake.ids, ["test.app.0"])
  }

  @MainActor
  func testFileWatchFollowsAtomicReplacementsAndStops() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("initial".utf8).write(to: file, options: .atomic)
    var values = [String]()
    let watch = ActivityWatch(
      url: file,
      changed: {
        if let str = try? String(contentsOf: file, encoding: .utf8) { values.append(str) }
      }, failed: { XCTFail("Lost file") })
    watch.start()
    defer { watch.stop() }
    XCTAssertEqual(values, ["initial"])
    for key in ["one", "two"] {
      for _ in 0..<3 { try Data(key.utf8).write(to: file, options: .atomic) }
      for _ in 0..<50 {
        if values.last == key { break }
        try await Task.sleep(for: .milliseconds(50))
      }
      XCTAssertEqual(values.last, key)
    }
    watch.stop()
    try Data("after".utf8).write(to: file, options: .atomic)
    try await Task.sleep(for: .milliseconds(650))
    XCTAssertEqual(values, ["initial", "one", "two"])
  }
}

extension EngineTests {
  func testMonitorLeaseRequiresLiveExclusiveOwnerAndMatchingSession() throws {
    let session = UUID()
    try Paths.prepare(records.directory)
    var owner =
      try XCTUnwrap(MonitorLease(in: records.directory, session: session)) as MonitorLease?
    XCTAssertFalse(MonitorLease.isReady(in: records.directory, pid: getpid()))
    XCTAssertNil(MonitorLease(in: records.directory, session: UUID()))
    XCTAssertEqual(owner?.ready(), true)
    XCTAssertTrue(MonitorLease.isReady(in: records.directory, pid: getpid(), session: session))
    XCTAssertFalse(MonitorLease.isReady(in: records.directory, pid: getpid(), session: UUID()))
    XCTAssertFalse(MonitorLease.isReady(in: records.directory, pid: getpid() + 1))
    owner = nil
    XCTAssertFalse(MonitorLease.isReady(in: records.directory, pid: getpid()))
    XCTAssertNotNil(MonitorLease(in: records.directory, session: UUID()))
  }

  func testBusyJournalPreservesNewSourceForRetry() async throws {
    let fake = Fake()
    let engine = make(fake)
    let base = try await engine.hide(expected: engine.inspect())
    let active = try await engine.beginSession(expected: base.journal)
    let client = Client(id: "test.next", name: "Next")
    fake.clients.append(client)
    let held = try records.lock()
    do {
      _ = try await engine.includeSources([client], expected: active.journal)
      XCTFail("Concurrent writer")
    } catch PreferenceError.busy {}
    close(held)
    XCTAssertEqual(try records.read(), active.journal)
    let after = try await engine.includeSources([client], expected: active.journal)
    XCTAssertEqual(after.ids, ["test.app.0", "test.next"])
  }

  func testUpgradeMergesOldUndoWithNewApps() async throws {
    let fake = Fake(["app.previous", "old.app"], menu: .hidden)
    try Paths.prepare(records.directory)
    let old =
      #"{"saved":{"added":["old.app"],"missingKey":false,"originalMenu":"allowed"},"version":1}"#
    try Data(old.utf8).write(to: records.directory.appendingPathComponent("undo.json"))
    let engine = make(fake)
    let before = try await engine.inspect()
    XCTAssertNil(before.journal.saved.session)
    let active = try await engine.beginSession(expected: before.journal)
    XCTAssertEqual(fake.writes, 0)
    _ = try await engine.includeSources(fake.clients, expected: active.journal)
    let current = try records.read()
    XCTAssertEqual(current.saved.added, ["old.app", "test.app.0"])
    let result = try await engine.restore(expected: current)
    XCTAssertEqual(result.activity.ids, ["app.previous"])
    XCTAssertEqual(result.menu, .allowed)
    XCTAssertFalse(result.canRestore)
  }

  func testRestoreBeforeAnyNewActivityStopsEmptySession() async throws {
    let fake = Fake(["app.previous"], count: 0, menu: .hidden)
    let engine = make(fake)
    let session = try await engine.beginSession(expected: Journal())
    let end = try await engine.restore(expected: session.journal)
    XCTAssertEqual(fake.writes, 0)
    XCTAssertEqual(end.journal, Journal())
    XCTAssertEqual(end.activity.ids, ["app.previous"])
  }
}

extension EngineTests {
  func testInputRequiresBothEnabledTapAndOwner() throws {
    let person: [String: Any] = [
      "identityKey": "bundle:example.keyboard", "displayName": "Demo",
      "auditToken": [0, 501, 20, 0, 0, 2345, 0, 0],
    ]
    let source: [String: Any] = ["client": person, "taps": [["identifier": 42]]]
    let data = try encode(["clients": [source]])
    let clients = try ActivityList.decode(list: nil, use: data, forNotice: true)
    let detail = try XCTUnwrap(clients.details["example.keyboard"])
    XCTAssertEqual(detail.subtitle(enabled: [.init(id: 42, pid: 2345)]), "正在访问键盘和鼠标")
    XCTAssertEqual(detail.subtitle(enabled: [.init(id: 42, pid: 7777)]), AccessDetail.fallback)
    XCTAssertEqual(detail.subtitle(enabled: [.init(id: 2, pid: 2345)]), AccessDetail.fallback)
    XCTAssertEqual(detail.subtitle(enabled: []), AccessDetail.fallback)
    let plain = try ActivityList.decode(list: nil, use: data)
    XCTAssertEqual(plain.clients, clients.clients)
    XCTAssertTrue(plain.details.isEmpty)
    let old = try ActivityList.decode(list: ["example.keyboard"], use: data, forNotice: true)
    XCTAssertTrue(old.details.isEmpty)
  }

  func testNoInputClaimFromUnknownOrStaleMetadata() {
    for audit in [[], [11, 12], [0, 0, 0, 0, 0, 0, 0, 0]] {
      let detail = AccessDetail(entry: [
        "client": ["auditToken": audit], "taps": [["identifier": 99]],
        "activities": [["kind": 1, "allApps": true]],
      ])
      XCTAssertTrue(detail.taps.isEmpty)
      XCTAssertEqual(detail.subtitle(enabled: [.init(id: 99, pid: 12)]), AccessDetail.fallback)
    }
  }

  func testRecentTargetsAreDistinctAndUsePastTense() {
    let first = ["identityKey": "bundle:test.notes", "displayName": "  备忘录\n"]
    let second = ["identityKey": "bundle:test.calendar", "displayName": "日历"]
    let untrusted = ["identityKey": "path:/tmp/test", "displayName": "未识别"]
    let one = AccessDetail(entry: ["activities": [["targets": [first, first, untrusted]]]])
    XCTAssertEqual(one.subtitle(enabled: []), "已访问备忘录")
    let two = AccessDetail(entry: [
      "activities": [["targets": [first]], ["targets": [first, second]]]
    ])
    XCTAssertEqual(two.subtitle(enabled: []), "已访问备忘录等 2 个 App")
  }
}

extension EngineTests {
  func testNoticeSettingIsIndependentOfSessionAndSurvivesRelaunch() throws {
    let preference = NoticePreference(directory: records.directory)
    XCTAssertTrue(preference.enabled)
    try Paths.prepare(records.directory)
    let original = Journal(Changes(added: ["example.app"], originalMenu: .allowed, session: UUID()))
    try records.save(original)
    try preference.save(false)
    XCTAssertFalse(NoticePreference(directory: records.directory).enabled)
    XCTAssertEqual(try records.read(), original)
    try records.save(Journal())
    XCTAssertFalse(preference.enabled)
    try preference.save(true)
    XCTAssertTrue(NoticePreference(directory: records.directory).enabled)
    XCTAssertEqual(try records.read(), Journal())
  }

  func testUnreadableNoticeSettingKeepsNoticesEnabled() throws {
    let preference = NoticePreference(directory: records.directory)
    try preference.save(false)
    try Data("{}".utf8).write(to: records.directory.appendingPathComponent("notice.json"))
    XCTAssertTrue(preference.enabled)
  }

  func testSkippedAdhocSourceDoesNotBlockMenuRefreshAndSignalResetsCleanly() async throws {
    let fake = Fake(["test.app.0"], count: 1, menu: .systemDefault)
    fake.skipped = 1
    let engine = make(fake)
    let initial = try await engine.inspect()
    let hidden = try await engine.hide(expected: initial)
    XCTAssertEqual(fake.signalStates, [false])
    let active = try await engine.beginSession(expected: hidden.journal)
    let session = try XCTUnwrap(active.journal.saved.session)
    let reapplied = try await engine.reapplyHiddenMenu(
      session: session, requireActiveSource: true, dwell: .zero, isLocked: { false })
    XCTAssertTrue(reapplied)
    XCTAssertEqual(fake.signalStates, [false, false])
    _ = try await engine.restore(expected: active.journal)
    XCTAssertEqual(fake.signalStates, [false, false, true])
  }

  func testSessionSourcesDetectsReactivatedHiddenClients() {
    let a = Client(id: "app.a", name: "A")
    let b = Client(id: "app.b", name: "B")
    var sources = SessionSources()
    _ = sources.candidates(ActivityList(hidden: [a.id, b.id], clients: []))
    XCTAssertFalse(sources.activatedExisting)
    // 0 -> 1 hidden client activates AXVisualSupportAgent's fallback menu extra.
    _ = sources.candidates(ActivityList(hidden: [a.id, b.id], clients: [a]))
    XCTAssertTrue(sources.activatedExisting)
    // Steady state with same active client does not retrigger.
    _ = sources.candidates(ActivityList(hidden: [a.id, b.id], clients: [a]))
    XCTAssertFalse(sources.activatedExisting)
    // Second already-hidden client joining triggers a check.
    _ = sources.candidates(ActivityList(hidden: [a.id, b.id], clients: [a, b]))
    XCTAssertTrue(sources.activatedExisting)
  }

  @MainActor
  func testOptionalWatchIgnoresMissingFileUntilCreated() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    var notifications = 0
    let watch = ActivityWatch(
      url: file, allowMissing: true, changed: { notifications += 1 },
      failed: { XCTFail("Optional watch must not fail when absent") })
    watch.start()
    defer { watch.stop() }
    watch.schedule()
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(notifications, 0)
    try Data("created".utf8).write(to: file, options: .atomic)
    watch.schedule()
    for _ in 0..<50 where notifications == 0 { try await Task.sleep(for: .milliseconds(40)) }
    XCTAssertEqual(notifications, 1)
  }

  func testResetAllRecoversOrphanedHiddenItemsAndEmptySession() async throws {
    let fake = Fake(["orphan.one", "test.app.0"], count: 1, menu: .hidden)
    let engine = make(fake)
    let initial = try await engine.inspect()
    XCTAssertTrue(initial.hasUntrackedHidden)
    XCTAssertEqual(initial.untrackedHiddenIDs, ["orphan.one", "test.app.0"])

    // Simulate user starting an empty session after losing undo.json, then choosing full reset.
    let resumed = try await engine.beginSession(expected: initial.journal)
    XCTAssertTrue(resumed.hasUntrackedHidden)
    XCTAssertTrue(resumed.journal.saved.added.isEmpty)

    let reset = try await engine.resetAll(expected: resumed, dwell: .zero)
    XCTAssertNil(reset.activity.hidden)
    XCTAssertEqual(reset.menu, .absent)
    XCTAssertEqual(reset.journal, Journal())
    XCTAssertFalse(reset.hasUntrackedHidden)
    XCTAssertEqual(fake.menuWrites, [.allowed, .absent])
    XCTAssertEqual(fake.signalStates, [true])
  }

  func testResetAllHonorsRecordedOriginalMenuAndRejectsStaleOrBlockedCalls() async throws {
    let fake = Fake(["orphan.old"], count: 1, menu: .systemDefault)
    let engine = make(fake)
    let hidden = try await engine.hide(expected: engine.inspect())
    XCTAssertTrue(hidden.hasUntrackedHidden)

    do {
      _ = try await make(fake, blocked: true).resetAll(expected: hidden, dwell: .zero)
      XCTFail("Blocked manager must reject reset")
    } catch is Failure {}

    let stale = Inspection(activity: hidden.activity, menu: .allowed, journal: hidden.journal)
    do {
      _ = try await engine.resetAll(expected: stale, dwell: .zero)
      XCTFail("Stale snapshot must reject reset")
    } catch PreferenceError.conflict {}

    let reset = try await engine.resetAll(expected: hidden, dwell: .zero)
    XCTAssertNil(reset.activity.hidden)
    XCTAssertEqual(reset.menu, .systemDefault)
    XCTAssertEqual(reset.journal, Journal())
  }
}
