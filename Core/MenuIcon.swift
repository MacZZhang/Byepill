import Foundation

// An observation describes the current UI. The engine checks the saved
// preference and session ownership separately before reapplying a setting.
enum MenuIcon: String, Equatable, Sendable {
  case visible, notDetected, unverified

  var description: String {
    switch self {
    case .visible: return "系统图标仍可交互"
    case .notDetected: return "暂未检测到可交互的图标"
    case .unverified: return "尚未确认图标是否可见"
    }
  }

  // The NoLive bridge reads a hit result. AX errors map to unknown.
  init(_ result: BPMenuObservation) {
    switch result {
    case .visible: self = .visible
    case .notDetected: self = .notDetected
    default: self = .unverified
    }
  }

  @MainActor static func observe() async -> Self {
    guard !Task.isCancelled, !BPDisplayIsLocked() else { return .unverified }
    let result = await Task.detached(priority: .utility) {
      autoreleasepool { MenuIcon(BPReadMenuIcon()) }
    }.value
    guard !Task.isCancelled, !BPDisplayIsLocked() else { return .unverified }
    return result
  }

  static func classifyOther(role: String?, systemBar: Bool) -> Self {
    Self(BPClassifyOtherMenuRole(role, systemBar))
  }
}

// Coalesce wake, screen, session and recreation events. A late sample catches
// menu reconstruction after unlock. Only the monitor supplies a reapply operation.
@MainActor final class MenuIconCheck {
  typealias Sample = @MainActor () async -> MenuIcon
  typealias Recreated = @MainActor () -> Bool
  typealias Reapply = @MainActor (MenuIcon) async -> Bool
  private enum Reason: Equatable {
    case manual
    case change
    case recreated(force: Bool)
    case wake
  }
  private let sample: Sample
  private let recreated: Recreated
  private let reapply: Reapply?
  private let publish: @MainActor (MenuIcon) -> Void
  private let settling: [Duration]
  private let recreationDelays: [Duration]
  private let verificationDelay: Duration
  private var pending: Task<Void, Never>?
  private var reason: Reason?

  // Read-only UI state. An unresolved observation can also be a completed result.
  var isChecking: Bool { pending != nil }

  init(
    settling: [Duration] = [.seconds(4), .seconds(4)],
    recreationDelays: [Duration] = [.milliseconds(250), .milliseconds(1500)],
    verificationDelay: Duration = .milliseconds(850),
    sample: @escaping Sample = { await MenuIcon.observe() },
    recreated: @escaping Recreated = { false },
    reapply: Reapply? = nil,
    publish: @escaping @MainActor (MenuIcon) -> Void
  ) {
    self.settling = settling
    self.recreationDelays = recreationDelays
    self.verificationDelay = verificationDelay
    self.sample = sample
    self.recreated = recreated
    self.reapply = reapply
    self.publish = publish
  }

  func afterWake() {
    guard reason != .wake else { return }
    stop()
    publish(.unverified)
    schedule(settling, for: .wake)
  }

  func checkRecreation(force: Bool = false) {
    switch reason {
    case .wake:
      return
    case .recreated(let existingForce) where existingForce || !force:
      return
    default:
      stop()
      schedule(recreationDelays, for: .recreated(force: force))
    }
  }

  func refresh(afterChange: Bool = false) {
    // App activation and helper updates can race a wake or active recreation pass.
    // They must not cancel the stronger recovery schedule.
    switch reason {
    case .wake, .recreated, .change:
      return
    default:
      stop()
      schedule(
        afterChange ? [.milliseconds(850), .seconds(3)] : [.zero],
        for: afterChange ? .change : .manual)
    }
  }

  private func schedule(_ delays: [Duration], for reason: Reason) {
    self.reason = reason
    let reapply = reason == .manual ? nil : self.reapply
    let recreated = self.recreated
    pending = Task { [weak self, sample, publish, verificationDelay] in
      var reapplied = false
      for (index, delay) in delays.enumerated() {
        do { try await Task.sleep(for: delay) } catch { return }
        guard !Task.isCancelled else { return }
        var value = await sample()
        guard !Task.isCancelled else { return }
        let signal = reason != .manual && recreated()
        // Without AX access, rely on the AnyHost recreation signal or a single
        // late-wake / forced-arm pass when an active source exists.
        let lateWake = reason == .wake && index == delays.count - 1
        let forced: Bool
        if case .recreated(true) = reason { forced = !reapplied } else { forced = false }
        let shouldRepair =
          value == .visible || signal || forced || (value == .unverified && lateWake && !reapplied)
        if let reapply, shouldRepair, await reapply(value) {
          reapplied = true
          do { try await Task.sleep(for: verificationDelay) } catch { return }
          value = await sample()
        }
        guard !Task.isCancelled else { return }
        publish(value)
      }
      if !Task.isCancelled { self?.stop() }
    }
  }

  func stop() {
    pending?.cancel()
    pending = nil
    reason = nil
  }

  deinit { pending?.cancel() }
}
