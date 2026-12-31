import Foundation

extension Inspection {
  var activitySummary: String {
    let added = journal.uncertain.added
    let owned = Set(added)
    let hiddenIDs = Set(activity.ids)
    let activeIDs = Set(activity.clients.map(\.id))
    let rows = activity.clients.map { client in
      let status: String
      if !hiddenIDs.contains(client.id) { status = "允许显示" }
      else if !owned.contains(client.id) { status = "原已隐藏" }
      else { status = journal.proposed == nil ? "本次隐藏" : "待核对" }
      return "\(client.displayName)  ·  \(status)"
    }
    var text = rows.isEmpty ? "暂无可识别的活跃 App" : rows.joined(separator: "\n")
    let inactive = added.filter { !activeIDs.contains($0) }
    if !inactive.isEmpty {
      text += "\n\n撤销记录中的非活跃来源\n" + inactive.joined(separator: "\n")
    }
    return text
  }

  var resetSummary: String {
    var rows = [String]()
    if menu == .hidden {
      switch journal.uncertain.originalMenu {
      case .allowed: rows.append("菜单栏图标 · 恢复为允许显示")
      case .systemDefault: rows.append("菜单栏图标 · 恢复为跟随系统")
      case .absent, .hidden, nil: rows.append("菜单栏图标 · 移除隐藏限制（恢复系统默认）")
      }
    }
    if journal.uncertain.session != nil {
      rows.append("持续隐藏 · 停止本次会话")
    }
    let hiddenSet = Set(activity.ids)
    let activeHidden = activity.clients.filter { hiddenSet.contains($0.id) }
    let activeIDs = Set(activeHidden.map(\.id))
    let inactiveHidden = activity.ids.filter { !activeIDs.contains($0) }
    let total = activeHidden.count + inactiveHidden.count
    if total > 0 {
      if !rows.isEmpty { rows.append("") }
      rows.append("实时活动 · 共恢复 \(total) 个已隐藏 App")
      rows.append(contentsOf: activeHidden.map { "\($0.displayName) (\($0.id))" })
      rows.append(contentsOf: inactiveHidden)
    } else if activity.hidden != nil {
      if !rows.isEmpty { rows.append("") }
      rows.append("实时活动 · 清理空的隐藏名单键")
    }
    return rows.joined(separator: "\n")
  }
}

extension Journal {
  var reviewSummary: String {
    let delta = uncertain
    var rows = [String]()
    switch delta.originalMenu {
    case .allowed: rows.append("菜单栏图标 · 原设置为允许显示")
    case .systemDefault: rows.append("菜单栏图标 · 原设置为跟随系统")
    case .absent: rows.append("菜单栏图标 · 原无记录（恢复时移除新增项）")
    default:
      if menuRefreshPending == true {
        rows.append("菜单栏图标 · 未记录原值，恢复后图标可能仍会隐藏")
      }
    }
    if delta.session != nil { rows.append("持续隐藏 · 停止本次会话") }
    if !delta.added.isEmpty {
      if !rows.isEmpty { rows.append("") }
      rows.append("实时活动 · 共 \(delta.added.count) 个 App")
      rows.append(contentsOf: delta.added)
    }
    return rows.joined(separator: "\n")
  }
}

enum Action: Equatable {
  case explain, firstRun, hide, resume, restore, review, details, refresh, running

  enum Tint { case green, blue, gray }

  func tint(canRestore: Bool) -> Tint {
    switch self {
    case .explain: return .gray
    case .firstRun, .hide, .resume: return .green
    case .running: return canRestore ? .blue : .green
    case .restore, .review, .details, .refresh: return .blue
    }
  }
}
struct Presentation: Equatable {
  let action: Action
  let badge: String
  let label: String
  let symbol: String
  var showsNoticeControls = false
  var confirmedHidden = false

  // Describe only the Live Activity if the independent menu icon is visible
  // or cannot be verified. The exact observation stays in Current Settings.
  private static func activityBadge(_ activity: ActivityList) -> String {
    if !activity.visible.isEmpty { return "显示中" }
    if activity.skipped > 0 { return "待核对" }
    return activity.clients.isEmpty ? "暂无实时活动" : "实时活动已收起"
  }

  static func make(
    supported: Bool, busy: String?, blocked: Bool, state: Inspection?, failed: Bool,
    monitoring: Bool = false, icon: MenuIcon = .unverified
  )
    -> Self
  {
    if !supported {
      return Self(action: .explain, badge: "无需隐藏", label: Platform.oldButton, symbol: "")
    }
    // A remembered preference or an already hidden menu item is not a live
    // session. Keep the controls stable during a refresh of an active session.
    let active =
      monitoring && state?.journal.saved.session != nil
      && state?.journal.needsReview == false && !blocked && !failed
    if let busy {
      return Self(
        action: .running, badge: "检查中", label: busy, symbol: "",
        showsNoticeControls: active)
    }
    if blocked {
      return Self(action: .details, badge: "由其他工具管理", label: "查看说明", symbol: "info.circle")
    }
    if failed {
      return Self(action: .refresh, badge: "待核对", label: "重新检查", symbol: "arrow.clockwise")
    }
    guard let state else {
      return Self(action: .firstRun, badge: "待授权", label: "一键隐藏", symbol: "eye.slash")
    }
    if state.journal.needsReview {
      return Self(action: .review, badge: "待核对", label: "核对并恢复", symbol: "exclamationmark.circle")
    }
    if state.journal.saved.session != nil && !monitoring {
      return Self(action: .resume, badge: "持续隐藏已暂停", label: "继续隐藏", symbol: "eye.slash")
    }
    if state.canRestore && state.journal.saved.session == nil && !state.activity.visible.isEmpty {
      return Self(action: .resume, badge: activityBadge(state.activity), label: "继续隐藏", symbol: "eye.slash")
    }
    let complete = state.hidden && icon == .notDetected
    if state.canRestore {
      return Self(
        action: .restore, badge: complete ? (active ? "持续隐藏" : "已隐藏") : activityBadge(state.activity),
        label: "恢复显示",
        symbol: "arrow.counterclockwise", showsNoticeControls: active,
        confirmedHidden: complete)
    }
    if state.hidden {
      return Self(
        action: .resume, badge: complete ? "已隐藏" : activityBadge(state.activity),
        label: "保持隐藏", symbol: "eye.slash", confirmedHidden: complete)
    }
    if state.canHide {
      return Self(
        action: .hide, badge: state.activity.visible.isEmpty ? "可隐藏" : "显示中", label: "一键隐藏",
        symbol: "eye.slash")
    }
    return Self(action: .refresh, badge: "暂无提示", label: "重新检查", symbol: "arrow.clockwise")
  }
}
