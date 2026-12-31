import CoreFoundation
import Foundation

struct Failure: LocalizedError, Sendable {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

enum PreferenceError: LocalizedError, Equatable {
  case busy, unsynced, conflict, invalid, unregistered, denied, corrupt, unsupported
  var errorDescription: String? {
    switch self {
    case .busy: return "另一份「\(Branding.displayName)」正在操作，请稍后重试。"
    case .unsynced: return "系统还没完成同步。请稍后重新检查，程序不会重复写入。"
    case .conflict: return "操作期间设置发生变化。已停止写入，请重新检查。"
    case .invalid: return "系统偏好格式无法识别，已停止操作。"
    case .unregistered: return "系统尚未创建这个小图标的记录。已保留现有设置，可稍后重试。"
    case .denied: return "文件访问已失效，请从“操作”菜单重新授权。"
    case .corrupt: return "撤销记录损坏或版本不兼容，已停止写入。请保留记录以便核对。"
    case .unsupported: return "请在 macOS 27.3 或更高版本中使用普通用户账户运行。"
    }
  }
}

enum MenuValue: String, Codable, Sendable { case absent, systemDefault, allowed, hidden }
struct Client: Equatable, Sendable, Identifiable {
  let id: String
  let name: String

  var displayName: String {
    let text = Self.singleLine(name)
    return text.isEmpty ? id : text
  }

  // Source and target names are supplied by other apps. Keep them on one
  // line without letting direction overrides rearrange adjacent status text.
  // Retain joiners used by scripts and emoji. Never change the stored ID.
  static func singleLine(_ raw: String) -> String {
    var result = ""
    var space = false
    var visible = false
    for scalar in raw.unicodeScalars {
      let p = scalar.properties
      if p.isBidiControl || scalar == "\u{200b}" || scalar == "\u{feff}" { continue }
      if p.isWhitespace || p.generalCategory == .control {
        space = !result.isEmpty
        continue
      }
      if space { result.append(" ") }
      space = false
      result.unicodeScalars.append(scalar)
      if !p.isDefaultIgnorableCodePoint { visible = true }
    }
    return visible ? result : ""
  }
}

// Used only when composing a notice. Keep volatile activity metadata separate
// from the Client identity and from the on-disk undo journal.
struct AccessDetail: Equatable, Sendable {
  struct Tap: Hashable, Sendable {
    let id: UInt32
    let pid: Int32
  }
  static let fallback = "系统与 App 保护覆盖"
  private(set) var taps = Set<Tap>()
  private(set) var targets: [String] = []

  init(entry: [String: Any]) {
    if let source = entry["client"] as? [String: Any],
      let audit = source["auditToken"] as? [UInt32], audit.count == 8,
      let pid = Int32(exactly: audit[5]), pid > 0
    {
      for tap in entry["taps"] as? [[String: Any]] ?? [] {
        if let identifier = tap["identifier"] as? UInt32 {
          taps.insert(Tap(id: identifier, pid: pid))
        }
      }
    }
    var seen = Set<String>()
    for activity in entry["activities"] as? [[String: Any]] ?? [] {
      for target in activity["targets"] as? [[String: Any]] ?? [] {
        guard let key = target["identityKey"] as? String, key.hasPrefix("bundle:"),
          ActivityList.valid(String(key.dropFirst(7))),
          let raw = target["displayName"] as? String
        else { continue }
        let name = Client.singleLine(raw)
        if !name.isEmpty, seen.insert(key).inserted { targets.append(name) }
      }
    }
  }

  func subtitle(enabled: Set<Tap>) -> String {
    if !taps.isDisjoint(with: enabled) { return "正在访问键盘和鼠标" }
    // A listed target alone does not establish that access is still ongoing.
    guard let first = targets.first else { return Self.fallback }
    return targets.count == 1 ? "已访问" + first : "已访问" + first + "等 \(targets.count) 个 App"
  }
}

struct ActivityList: Equatable, Sendable {
  let hidden: [String]?
  let clients: [Client]
  var skipped = 0
  var details: [String: AccessDetail] = [:]
  var ids: [String] { hidden ?? [] }
  var visible: [Client] {
    let known = Set(ids)
    return clients.filter { !known.contains($0.id) }
  }
  static func valid(_ id: String) -> Bool {
    !id.isEmpty && id.utf8.count < 512 && id.contains(".")
      && id.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
          || [45, 46, 95].contains($0)
      }
  }
  static func decode(list: Any?, use: Any?, forNotice: Bool = false) throws -> Self {
    let names = list as? [String]
    if list != nil && names == nil { throw PreferenceError.invalid }
    guard let use else { return Self(hidden: names, clients: []) }
    guard let data = use as? Data,
      let top = try PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let entries = top["clients"] as? [[String: Any]]
    else { throw PreferenceError.invalid }
    var found = [Client]()
    var context = [String: AccessDetail]()
    let hidden = Set(names ?? [])
    var seen = Set<String>()
    var skipped = 0
    for entry in entries {
      guard let details = entry["client"] as? [String: Any],
        let key = details["identityKey"] as? String, key.hasPrefix("bundle:")
      else {
        skipped += 1
        continue
      }
      let id = String(key.dropFirst(7))
      guard valid(id) else {
        skipped += 1
        continue
      }
      if seen.insert(id).inserted {
        found.append(Client(id: id, name: details["displayName"] as? String ?? id))
        if forNotice && !hidden.contains(id) { context[id] = AccessDetail(entry: entry) }
      }
    }
    return Self(hidden: names, clients: found, skipped: skipped, details: context)
  }
}

struct MenuDocument {
  static let identifier = "com.apple.accessibility.AXVisualSupportAgent"
  static let location = ["bundle": ["_0": identifier]]
  let raw: Data?
  let value: MenuValue
  private let index: Int?
  private let records: [Any]
  private let format: PropertyListSerialization.PropertyListFormat
  init(_ raw: Data?) throws {
    self.raw = raw
    var fmt = PropertyListSerialization.PropertyListFormat.binary
    var items = [Any]()
    if let raw {
      guard
        let decoded = try PropertyListSerialization.propertyList(from: raw, format: &fmt) as? [Any],
        decoded.count.isMultiple(of: 2), fmt != .openStep
      else { throw PreferenceError.invalid }
      items = decoded
    }
    self.format = fmt
    records = items
    let hits = stride(from: 0, to: items.count, by: 2).filter {
      (items[$0] as? [String: [String: String]]) == Self.location
    }
    guard hits.count <= 1 else { throw PreferenceError.invalid }
    guard let i = hits.first else {
      index = nil
      value = .absent
      return
    }
    index = i + 1
    guard let entry = items[i + 1] as? [String: Any] else { throw PreferenceError.invalid }
    guard let flag = entry["isAllowed"] else {
      value = .systemDefault
      return
    }
    guard let bool = flag as? NSNumber, CFGetTypeID(bool) == CFBooleanGetTypeID()
    else { throw PreferenceError.invalid }
    value = bool.boolValue ? .allowed : .hidden
  }

  func changing(to target: MenuValue) throws -> Data? {
    var copy = records
    if target == .absent {
      guard let index else { return raw }
      copy.removeSubrange((index - 1)...index)
      if copy.isEmpty { return nil }
      return try Self.encodeRecords(copy, format: format)
    }
    if let index {
      guard var item = records[index] as? [String: Any] else {
        throw PreferenceError.invalid
      }
      if target == .systemDefault {
        item.removeValue(forKey: "isAllowed")
      } else {
        item["isAllowed"] = (target == .allowed)
      }
      copy[index] = item
      return try Self.encodeRecords(copy, format: format)
    }
    guard target != .systemDefault else {
      throw PreferenceError.unregistered
    }
    let created: [String: Any] = [
      "isAllowed": (target == .allowed),
      "location": Self.location,
      "menuItemLocations": [Self.location],
    ]
    copy = [Self.location, created] + copy
    return try Self.encodeRecords(copy, format: raw == nil ? .binary : format)
  }

  private static func encodeRecords(
    _ copy: [Any], format: PropertyListSerialization.PropertyListFormat
  ) throws -> Data {
    let data = try PropertyListSerialization.data(
      fromPropertyList: copy, format: format, options: 0)
    guard
      let decoded = try PropertyListSerialization.propertyList(from: data, format: nil) as? NSArray,
      decoded.isEqual(to: copy)
    else { throw PreferenceError.invalid }
    return data
  }
}

enum Platform {
  static let oldButton = "恭喜你，并不需要我的帮助"
  static let oldExplanation = "只有使用 macOS 27.3 及以上版本的用户才需要这个软件。"
  static func supports(_ version: OperatingSystemVersion) -> Bool {
    version.majorVersion > 27 || (version.majorVersion == 27 && version.minorVersion >= 3)
  }
}
