// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Track independent suspension reasons. A dark wake, switching users or ending
/// the screen saver is not proof that the user is back at an unlocked desktop.
@MainActor final class DisplayLifecycle {
  private enum Blocker: Hashable { case sleep, screens, inactiveUser, lock, saver }
  private var reasons: Set<Blocker> = []
  private let locked: @MainActor () -> Bool
  private let resumeHint: @MainActor () -> Void
  private let changed: @MainActor (Bool) -> Void
  private var source: BPDisplayObserver?
  private var recheck: Task<Void, Never>?
  private(set) var suspended = false

  init(
    workspace: NotificationCenter? = nil,
    distributed: NotificationCenter = DistributedNotificationCenter.default(),
    headless: Bool = false,
    locked: @escaping @MainActor () -> Bool = { BPDisplayIsLocked() },
    resumeHint: @escaping @MainActor () -> Void = {},
    changed: @escaping @MainActor (Bool) -> Void
  ) {
    self.changed = changed
    self.locked = locked
    self.resumeHint = resumeHint
    if locked() {
      reasons.insert(.lock)
      suspended = true
    }
    let ws = headless ? workspace : (workspace ?? NSWorkspace.shared.notificationCenter)
    source = BPDisplayObserver(
      workspace: ws, distributed: distributed, systemPower: headless
    ) { [weak self] name in
      MainActor.assumeIsolated { self?.receive(name) }
    }
  }

  private func receive(_ name: Notification.Name) {
    guard source != nil else { return }
    let wasSuspended = suspended
    switch name {
    case NSWorkspace.willSleepNotification: reasons.insert(.sleep)
    case NSWorkspace.screensDidSleepNotification: reasons.insert(.screens)
    case NSWorkspace.sessionDidResignActiveNotification: reasons.insert(.inactiveUser)
    case NSWorkspace.didWakeNotification: reasons.remove(.sleep)
    case NSWorkspace.screensDidWakeNotification: reasons.remove(.screens)
    case NSWorkspace.sessionDidBecomeActiveNotification: reasons.remove(.inactiveUser)
    case Notification.Name("com.apple.screensaver.didstart"): reasons.insert(.saver)
    case Notification.Name("com.apple.screensaver.didstop"): reasons.remove(.saver)
    case Notification.Name("com.apple.screenIsLocked"):
      recheck?.cancel()
      reasons.insert(.lock)
      update()
      return
    case Notification.Name("com.apple.screenIsUnlocked"):
      // An unlock hint can precede the session dictionary by one run-loop turn.
      // Never use a distributed notification by itself to mark the screen ready.
      recheck?.cancel()
      if locked() {
        // A suspended process may have missed the matching lock event.
        reasons.insert(.lock)
        recheck = Task { [weak self] in
          for delay in [200, 800, 2000] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard !Task.isCancelled, let self, self.source != nil else { return }
            if !self.locked() {
              self.reasons.remove(.lock)
              self.update()
              return
            }
          }
        }
      } else {
        reasons.remove(.lock)
      }
      update()
      return
    default: return
    }
    if locked() {
      reasons.insert(.lock)
    } else if name == NSWorkspace.sessionDidBecomeActiveNotification
      || name == NSWorkspace.screensDidWakeNotification
    {
      // An unlock broadcast can be dropped while this process is suspended.
      // A foreground workspace transition is another opportunity to verify it.
      reasons.remove(.lock)
    }
    update()
    if !wasSuspended && !suspended,
      name == NSWorkspace.didWakeNotification || name == NSWorkspace.screensDidWakeNotification
        || name == NSWorkspace.sessionDidBecomeActiveNotification
    {
      // A process can miss the sleep notification. Keep ordinary state
      // transitions separate so duplicate wake events can be coalesced.
      resumeHint()
    }
  }

  private func update() {
    let next = !reasons.isEmpty
    guard next != suspended else { return }
    suspended = next
    changed(next)
  }

  func stop() {
    recheck?.cancel()
    recheck = nil
    source?.invalidate()
    source = nil
  }

  deinit { recheck?.cancel() }
}
