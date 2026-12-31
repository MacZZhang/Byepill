import Darwin
import Foundation

struct Inspection: Equatable, Sendable {
  let activity: ActivityList
  let menu: MenuValue
  let journal: Journal
  var canRestore: Bool { !journal.uncertain.empty }
  var activitiesHidden: Bool { activity.visible.isEmpty && activity.skipped == 0 }
  // Transaction precondition only. The live menu can diverge from this preference.
  var hidden: Bool { menu == .hidden && activitiesHidden }
  var canHide: Bool {
    !activity.visible.isEmpty || menu == .allowed || menu == .systemDefault
      || (menu == .absent && (!activity.clients.isEmpty || activity.skipped > 0))
  }
  var untrackedHiddenIDs: [String] {
    let owned = Set(journal.uncertain.added)
    return activity.ids.filter { !owned.contains($0) }
  }
  var hasUntrackedHidden: Bool {
    !untrackedHiddenIDs.isEmpty || (menu == .hidden && journal.uncertain.originalMenu == nil)
  }
}

actor Engine {
  let store: any Preferences
  let records: RecordStore
  let attempts: Int
  let wait: UInt64
  private let blocked: @Sendable () -> Bool

  init(
    store: any Preferences, records: RecordStore, attempts: Int = 80, wait: UInt64 = 250_000_000,
    blocked: @escaping @Sendable () -> Bool = { OtherManager.isRunning() }
  ) {
    self.store = store
    self.records = records
    self.attempts = attempts
    self.wait = wait
    self.blocked = blocked
  }

  // Retry observations only. A slow cfprefsd flush must never trigger another write.
  private func observe<T>(limit: Int? = nil, _ read: () throws -> T) async throws -> T {
    let count = min(attempts, limit ?? attempts)
    for index in 0..<count {
      do { return try read() } catch PreferenceError.unsynced where index + 1 < count {
        try await Task.sleep(nanoseconds: wait)
      }
    }
    throw PreferenceError.unsynced
  }

  private func load() async throws -> Inspection {
    try await observe {
      try Inspection(activity: store.activity(), menu: store.menu().value, journal: records.read())
    }
  }

  func inspect() async throws -> Inspection {
    // A foreground activation can coincide with the helper verifying a change.
    for index in 0..<attempts {
      do {
        let fd = try records.lock()
        defer { close(fd) }
        return try await load()
      } catch PreferenceError.busy where index + 1 < attempts {
        try await Task.sleep(nanoseconds: wait)
      }
    }
    throw PreferenceError.busy
  }

  private func change(
    from old: Changes, to next: Changes, apply: () throws -> Void, verify: () throws -> Bool
  ) async throws {
    guard !blocked() else { throw Failure("另一个工具正在管理提示，请先停止它再操作。") }
    try records.save(Journal(old, proposed: next))
    do { try apply() } catch let error as PreferenceError where error != .unsynced {
      // The backend throws these errors only before it begins writing.
      try records.save(Journal(old))
      throw error
    } catch PreferenceError.unsynced { /* Check the actual result below. */  }
    try await observe {
      guard try verify() else { throw PreferenceError.unsynced }
    }
    try records.save(Journal(next))
  }

  // First transaction. Only an explicit full-scope action can start a session.
  func hide(expected: Inspection, only: Set<String>? = nil) async throws -> Inspection {
    let fd = try records.lock()
    defer { close(fd) }
    let before = try await load()
    guard before == expected, !before.canRestore else { throw PreferenceError.conflict }
    let added = before.activity.visible.map(\.id).filter { only?.contains($0) ?? true }
    var done = Changes()
    if !added.isEmpty {
      let next = Changes(added: added, missingKey: before.activity.hidden == nil)
      let updated = before.activity.ids + added
      try await change(
        from: done, to: next,
        apply: {
          try store.writeActivity(updated, expected: before.activity)
        }, verify: { try store.activity().hidden == updated })
      done = next
    }

    // On a clean Mac, Control Center may not create a trackedApplications entry
    // on disk when AXVisualSupportAgent switches to its fallback status item.
    // Give the system a brief window to register on its own, then insert a
    // reversible record (originalMenu == .absent) if still absent.
    var menu = try await observe { try store.menu() }
    if menu.value == .absent && !added.isEmpty {
      for _ in 0..<min(attempts, 3) {
        try await Task.sleep(nanoseconds: wait)
        menu = try await observe { try store.menu() }
        if menu.value != .absent { break }
      }
    }
    guard menu.value == before.menu || before.menu == .absent || menu.value == .hidden
    else { throw PreferenceError.conflict }
    if menu.value != .hidden {
      let wasAbsent = menu.value == .absent
      var next = done
      next.originalMenu = menu.value
      try await change(
        from: done, to: next,
        apply: {
          try store.writeMenu(.hidden, expected: menu)
        }, verify: { try store.menu().value == .hidden })
      if !wasAbsent || only != nil {
        store.resetMenuExtraSignal(clear: false)
      }
    }
    return try await load()
  }

  // A single-app selection, migrated v0.2 record or bare launch never opts in.
  func beginSession(expected: Journal) async throws -> Inspection {
    let fd = try records.lock()
    defer { close(fd) }
    let before = try await load()
    guard before.journal == expected, !expected.needsReview, !blocked(),
      !expected.saved.empty || before.hidden
    else { throw PreferenceError.conflict }
    var active = expected.saved
    if active.originalMenu == nil, before.menu != .hidden, before.activitiesHidden {
      let menu = try await observe { try store.menu() }
      var next = active
      next.originalMenu = menu.value
      try await change(
        from: active, to: next,
        apply: { try store.writeMenu(.hidden, expected: menu) },
        verify: { try store.menu().value == .hidden })
      if menu.value != .absent {
        store.resetMenuExtraSignal(clear: false)
      }
      active = next
    }
    if active.session == nil { active.session = UUID() }
    try records.save(Journal(active))
    return try await load()
  }

  // Recheck the exact set of observed clients before merging additions. A different
  // session, concurrent user edits or a changed client identity invalidate it.
  func includeSources(_ sources: [Client], expected: Journal) async throws -> ActivityList {
    let fd = try records.lock()
    defer { close(fd) }
    let current = try await observe { try store.activity() }
    let journal = try records.read()
    guard journal.saved.session != nil, !expected.needsReview, journal == expected,
      !sources.isEmpty, Set(sources.map(\.id)).count == sources.count,
      sources.allSatisfy({ current.visible.contains($0) && ActivityList.valid($0.id) })
    else { throw PreferenceError.conflict }
    var next = expected.saved
    if next.added.isEmpty { next.missingKey = current.hidden == nil }
    let additions = sources.map(\.id)
    let owned = Set(next.added)
    next.added += additions.filter { !owned.contains($0) }
    let updated = current.ids + additions
    try await change(
      from: expected.saved, to: next,
      apply: { try store.writeActivity(updated, expected: current) },
      verify: { try store.activity().hidden == updated })
    return try await observe { try store.activity() }
  }

  // Adapted from NoLive v26.12.21. An already hidden menu item needs an actual
  // preference transition for Control Center to apply the setting again.
  func reapplyHiddenMenu(
    session: UUID, requireActiveSource: Bool, dwell: Duration = .milliseconds(250),
    isLocked: @Sendable () -> Bool = { BPDisplayIsLocked() }
  ) async throws -> Bool {
    let fd = try records.lock()
    defer { close(fd) }
    let journal = try records.read()
    guard journal.saved.session == session, !journal.needsReview else { return false }
    let activity = try await observe(limit: 8) { try store.activity() }
    guard activity.visible.isEmpty,
      !requireActiveSource || !activity.clients.isEmpty || activity.skipped > 0
    else { return false }
    let menu = try await observe(limit: 8) { try store.menu() }
    guard menu.value == .hidden, !blocked(), !isLocked(), !Task.isCancelled else { return false }

    try records.save(Journal(journal.saved, menuRefreshPending: true))
    guard !isLocked(), !Task.isCancelled else {
      try records.save(journal)
      return false
    }
    do {
      try store.writeMenu(.allowed, expected: menu)
    } catch let error as PreferenceError where error != .unsynced {
      try records.save(journal)
      throw error
    } catch PreferenceError.unsynced {
      // The temporary value may already have been written.
    }

    // Once the temporary value may be on disk, even a new sleep or quit must
    // close the transition. Cancellation only shortens the dwell.
    try? await Task.sleep(for: dwell)
    return try await Task {
      let changed = try await finishMenuRefresh(to: .hidden)
      if changed { store.resetMenuExtraSignal(clear: false) }
      try records.save(journal)
      return changed
    }.value
  }

  private func finishMenuRefresh(to target: MenuValue) async throws -> Bool {
    // An unrelated item can be registered during a wake. Read the current
    // document before retrying a write rejected by the compare-and-set check.
    for _ in 0..<3 {
      let menu = try await observe(limit: 8) { try store.menu() }
      guard menu.value == .allowed else { return false }
      if target == .allowed { return true }
      do { try store.writeMenu(target, expected: menu) } catch PreferenceError.conflict {
        continue
      } catch PreferenceError.unsynced {
        // Confirm the outcome without submitting another write.
      }
      try await observe(limit: 8) {
        guard try store.menu().value == target else { throw PreferenceError.unsynced }
      }
      return true
    }
    throw PreferenceError.conflict
  }

  func restore(expected: Journal, reviewed: Journal? = nil) async throws -> Inspection {
    let fd = try records.lock()
    defer { close(fd) }
    let journal = try records.read()
    // A modal review may outlive the snapshot it displayed. Require both
    // the latest inspection and the exact user-approved record under lock.
    let requiredReview = journal.needsReview ? journal : nil
    guard journal == expected, reviewed == requiredReview else {
      throw PreferenceError.conflict
    }
    var done = journal.uncertain
    if journal.menuRefreshPending == true {
      guard !blocked() else { throw PreferenceError.conflict }
      let target = done.originalMenu ?? .hidden
      if try await finishMenuRefresh(to: target) {
        store.resetMenuExtraSignal(clear: target != .hidden)
        done.originalMenu = nil
      }
    }
    if done.session != nil {
      // Clear the pending flag and session in one commit. A crash may leave
      // a review to finish, but must not leave a resumable session behind.
      done.session = nil
      try records.save(Journal(done))
    }
    if !done.added.isEmpty {
      let live = try await observe { try store.activity() }
      let own = Set(done.added)
      let kept = live.ids.filter { !own.contains($0) }
      let next = Changes(originalMenu: done.originalMenu)
      if kept != live.ids {
        let result: [String]? = kept.isEmpty && done.missingKey ? nil : kept
        try await change(
          from: done, to: next,
          apply: {
            try store.writeActivity(result, expected: live)
          }, verify: { try store.activity().hidden == result })
      } else {
        try records.save(Journal(next))
      }
      done = next
    }
    if let original = done.originalMenu {
      let menu = try await observe { try store.menu() }
      if menu.value == .hidden {
        try await change(
          from: done, to: Changes(),
          apply: {
            try store.writeMenu(original, expected: menu)
          }, verify: { try store.menu().value == original })
        store.resetMenuExtraSignal(clear: true)
      } else {
        // An external edit, including removal of the record, wins.
        try records.save(Journal())
      }
    }
    return try await load()
  }

  // Fallback recovery when undo.json was lost across reinstalls or another tool
  // left items hidden without an uninstall path. Requires explicit user confirmation.
  func resetAll(
    expected: Inspection, dwell: Duration = .milliseconds(150)
  ) async throws -> Inspection {
    let fd = try records.lock()
    defer { close(fd) }
    guard !blocked() else { throw Failure("另一个工具正在管理提示，请先停止它再操作。") }
    let before = try await load()
    guard before == expected, !before.journal.needsReview else {
      throw PreferenceError.conflict
    }
    var remaining = before.journal.saved
    if remaining.session != nil {
      remaining.session = nil
      try records.save(Journal(remaining))
    }
    if before.activity.hidden != nil {
      let live = try await observe { try store.activity() }
      let cleared = Changes(originalMenu: remaining.originalMenu)
      try await change(
        from: remaining, to: cleared,
        apply: { try store.writeActivity(nil, expected: live) },
        verify: { try store.activity().hidden == nil })
      remaining = cleared
    }
    let menu = try await observe { try store.menu() }
    if menu.value == .hidden {
      let target = remaining.originalMenu ?? .absent
      if target == .absent {
        // Flip through .allowed first so MenuBarAgent updates its live status-item
        // state in memory before removing the record from trackedApplications.
        try records.save(
          Journal(
            Changes(originalMenu: .absent, session: UUID()),
            menuRefreshPending: true))
        do {
          try store.writeMenu(.allowed, expected: menu)
        } catch let error as PreferenceError where error != .unsynced {
          try records.save(Journal(remaining))
          throw error
        } catch PreferenceError.unsynced {}
        try await observe(limit: 8) {
          guard try store.menu().value == .allowed else { throw PreferenceError.unsynced }
        }
        try? await Task.sleep(for: dwell)
        _ = try await finishMenuRefresh(to: .absent)
        store.resetMenuExtraSignal(clear: true)
        try records.save(Journal())
      } else {
        try await change(
          from: remaining, to: Changes(),
          apply: { try store.writeMenu(target, expected: menu) },
          verify: { try store.menu().value == target })
        store.resetMenuExtraSignal(clear: true)
      }
    } else {
      store.resetMenuExtraSignal(clear: true)
      try records.save(Journal())
    }
    return try await load()
  }
}
