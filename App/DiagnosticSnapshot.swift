// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Only presentation values survive capture. In particular, never keep a client,
// bookmark, URL, error description or session identifier in a shareable report.
struct DiagnosticSnapshot {
  enum Observation: Equatable {
    case suspended, checking, visible, notDetected, unknown

    init(icon: MenuIcon, checking: Bool, suspended: Bool) {
      if suspended {
        self = .suspended
      } else if checking {
        self = .checking
      } else {
        switch icon {
        case .visible: self = .visible
        case .notDetected: self = .notDetected
        case .unverified: self = .unknown
        }
      }
    }

    var text: String {
      switch self {
      case .suspended: return "检查已暂停"
      case .checking: return "正在检查"
      case .visible: return MenuIcon.visible.description
      case .notDetected: return MenuIcon.notDetected.description
      case .unknown: return "无法确认图标是否可见"
      }
    }
  }

  enum Access: String {
    case unsupported = "当前系统无需使用"
    case busy = "正在处理"
    case blocked = "由其他工具管理"
    case failed = "检查失败"
    case missing = "待授权"
    case ready = "上次读取成功"

    init(supported: Bool, busy: Bool, blocked: Bool, failed: Bool, hasResult: Bool) {
      if !supported {
        self = .unsupported
      } else if busy {
        self = .busy
      } else if blocked {
        self = .blocked
      } else if failed {
        self = .failed
      } else {
        self = hasResult ? .ready : .missing
      }
    }
  }

  struct Helper {
    enum Source: String {
      case none = "—"
      case unknown = "无法确认"
      case other = "来自另一份 App"
      case updated = "本 App · 启动后文件有更新"
      case bundled = "来自本 App"
    }

    let count: Int
    var launched: Date?
    var fromThisBundle: Bool?
    var fileUpdated: Date?
    var matchesSession = false

    var source: Source {
      guard count == 1, let fromThisBundle else { return count == 0 ? .none : .unknown }
      if !fromThisBundle { return .other }
      if let launched, let fileUpdated, fileUpdated > launched { return .updated }
      return .bundled
    }
  }

  struct Field {
    let title: String
    let value: String
    var attention = false

    init(_ title: String, _ value: String, attention: Bool = false) {
      self.title = title
      self.value = value
      self.attention = attention
    }
  }

  let version: String
  let system: String
  let captured: Date
  let runtime: [Field]
  let settings: [Field]

  init(
    version: String, system: OperatingSystemVersion, captured: Date, launched: Date?,
    fileUpdated: Date?, helper: Helper, access: Access, state: Inspection?, readAt: Date?,
    observation: Observation, notices: Bool
  ) {
    self.version = version
    let patch = system.patchVersion == 0 ? "" : ".\(system.patchVersion)"
    self.system = "macOS \(system.majorVersion).\(system.minorVersion)" + patch
    self.captured = captured
    // A failed refresh may leave a previous Inspection in the main window for undo.
    // It must not be presented as a fresh observation.
    let checked = access == .ready ? state : nil
    let needsReview = checked?.journal.needsReview == true
    let hasSession = checked?.journal.saved.session != nil
    let matched = hasSession && helper.count == 1 && helper.matchesSession
    let session: String
    if checked == nil {
      session = "未核对"
    } else if needsReview {
      session = "有待核对的更改"
    } else if !hasSession {
      session = helper.count == 0 ? "未启用" : "没有对应的会话记录"
    } else if helper.count == 0 {
      session = "已暂停"
    } else {
      session = matched ? "与当前会话匹配" : "无法确认匹配"
    }

    let process: String
    switch helper.count {
    case 0: process = "未运行"
    case 1: process = helper.launched.map { "启动于 " + Self.time($0) } ?? "运行中"
    default: process = "检测到 \(helper.count) 个进程"
    }
    let replaced = launched.flatMap { start in fileUpdated.map { $0 > start } } ?? false
    runtime = [
      Field("主程序启动", Self.time(launched)),
      Field(
        "程序文件更新", (replaced ? "启动后有更新 · " : "") + Self.time(fileUpdated),
        attention: replaced),
      Field("后台助手", process, attention: helper.count > 1),
      Field(
        "助手来源", helper.source.rawValue, attention: helper.count > 0 && helper.source != .bundled),
      Field(
        "助手会话", session,
        attention: needsReview || (checked != nil && !matched && (hasSession || helper.count > 0))),
    ]

    let reminder: String
    if !notices {
      reminder = "已关闭"
    } else if checked == nil || needsReview {
      reminder = "偏好已开 · 状态未确认"
    } else if matched && helper.source == .bundled {
      reminder = "已开启"
    } else if matched {
      reminder = "偏好已开 · 助手版本待确认"
    } else if helper.count > 0 {
      reminder = "偏好已开 · 会话未确认"
    } else {
      reminder = "偏好已开 · 当前未启用"
    }
    let sample = checked == nil ? "无本次结果" : observation.text
    settings = [
      Field("文件访问", access.rawValue, attention: access == .failed || access == .blocked),
      Field("上次成功读取", Self.time(readAt)),
      Field("实时活动设置", Self.activityText(checked?.activity)),
      Field("菜单栏设置", Self.menuText(checked?.menu)),
      Field(
        "图标实测（主程序）", sample,
        attention: checked != nil
          && (observation == .unknown || (observation == .visible && checked?.menu == .hidden))),
      Field("3 秒提醒", reminder),
    ]
  }

  private static func activityText(_ list: ActivityList?) -> String {
    guard let list else { return "—" }
    if list.clients.isEmpty && list.skipped == 0 { return "暂无活跃来源" }
    let visible = list.visible.count
    var text = "允许显示 \(visible) 项 · 收起 \(list.clients.count - visible) 项"
    if list.skipped > 0 { text += " · 未识别 \(list.skipped) 项" }
    return text
  }

  static func menuText(_ value: MenuValue?) -> String {
    switch value {
    case .allowed: return "允许显示"
    case .hidden: return "设为隐藏"
    case .absent: return "尚无记录"
    case .systemDefault: return "跟随系统"
    case nil: return "—"
    }
  }

  static func time(_ date: Date?) -> String {
    guard let date else { return "—" }
    return date.formatted(date: .numeric, time: .standard)
  }

  var summary: String {
    (["ByePill \(version) · \(system)", "快照 · " + Self.time(captured)]
      + (runtime + settings).map { $0.title + " · " + $0.value }).joined(separator: "\n")
  }
}
