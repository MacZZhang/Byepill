import Darwin
import Foundation

// No copy of the user's complete settings. A pending write has an uncertain
// outcome after a crash and needs explicit review before it can be undone.
struct Changes: Codable, Equatable, Sendable {
  var added: [String] = []
  var missingKey = false
  var originalMenu: MenuValue?
  var session: UUID?
  var empty: Bool { added.isEmpty && originalMenu == nil && session == nil }
  var valid: Bool {
    added.allSatisfy(ActivityList.valid) && Set(added).count == added.count
      && originalMenu != .hidden && (!missingKey || !added.isEmpty)
  }
}

struct Journal: Codable, Equatable, Sendable {
  let version: Int
  let saved: Changes
  let proposed: Changes?
  let menuRefreshPending: Bool?
  init(_ saved: Changes = Changes(), proposed: Changes? = nil, menuRefreshPending: Bool = false) {
    // A v1 reader skips unknown JSON keys. It must reject an interrupted
    // operation instead of treating the saved session as ready to resume.
    self.version = menuRefreshPending ? 2 : 1
    self.saved = saved
    self.proposed = proposed
    self.menuRefreshPending = menuRefreshPending ? true : nil
  }
  var uncertain: Changes {
    guard let proposed else { return saved }
    let previous = Set(saved.added)
    return Changes(
      added: saved.added + proposed.added.filter { !previous.contains($0) },
      missingKey: saved.missingKey || proposed.missingKey,
      originalMenu: saved.originalMenu ?? proposed.originalMenu,
      session: saved.session ?? proposed.session)
  }
  var needsReview: Bool { proposed != nil || menuRefreshPending == true }

  fileprivate func validated() throws -> Journal {
    guard saved.valid else { throw PreferenceError.corrupt }
    if let proposed, !proposed.valid || !uncertain.valid {
      throw PreferenceError.corrupt
    }
    if menuRefreshPending == true {
      guard (version == 1 || version == 2), saved.session != nil, proposed == nil else {
        throw PreferenceError.corrupt
      }
      // The first build with this flag wrote v1. Upgrade it in memory only.
      return version == 1 ? Journal(saved, menuRefreshPending: true) : self
    }
    guard version == 1 else { throw PreferenceError.corrupt }
    return self
  }
}

struct RecordStore: Sendable {
  let directory: URL
  private var file: URL { directory.appendingPathComponent("undo.json") }
  func read() throws -> Journal {
    // Only ENOENT means there is nothing to restore. Validate and read the
    // same descriptor, including when another process replaces the path.
    let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      if errno == ENOENT { return Journal() }
      throw PreferenceError.corrupt
    }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG,
      let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
      let journal = try? JSONDecoder().decode(Journal.self, from: bytes)
    else { throw PreferenceError.corrupt }
    return try journal.validated()
  }
  func save(_ journal: Journal) throws {
    let state = try journal.validated()
    if state.saved.empty && !state.needsReview {
      try Paths.removeLocalFile(file)
      return
    }
    try JSONEncoder().encode(state).write(to: file, options: .atomic)
  }
  // Serialize changes from multiple builds or simultaneous launches.
  func lock() throws -> Int32 {
    try Paths.prepare(directory)
    let path = directory.appendingPathComponent("changes.lock").path
    let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw PreferenceError.denied }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(),
      (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
      close(fd)
      throw PreferenceError.denied
    }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      let busy = errno == EWOULDBLOCK
      close(fd)
      throw busy ? PreferenceError.busy : PreferenceError.denied
    }
    return fd
  }
}
