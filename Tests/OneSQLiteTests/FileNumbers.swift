import CSQLite
import Foundation
import Synchronization
import Testing

/// The numbers of a test's own files as the system gives them where a test cannot bring it to: on a FAT or exFAT volume, or on
/// another disk. `stat`, `fstat` and `lstat`, by which the package and SQLite ask for them, are the functions below in this test
/// program, as the linker takes a program's own before the system's (`FolderSyncs` does so with `fsync`), and nothing of the
/// package is made for it.
enum FileNumbers {
  /// Which file it is by the system's own answer.
  private struct Numbers: Hashable {
    let volume: UInt64
    let number: UInt64
    init(_ found: stat) {
      volume = UInt64(truncatingIfNeeded: found.st_dev)
      number = UInt64(truncatingIfNeeded: found.st_ino)
    }
  }

  private static let folders = Mutex<Set<String>>([])
  /// The number that each of these files is said to have, on another volume than its own. Each has `mark` for its permissions,
  /// and of no other file is this asked: Swift's runtime calls `stat` as this program is loaded, before it can make this.
  private static let onAnotherDisk = Mutex<[Numbers: UInt64]>([:])
  private static var mark: mode_t { 0o614 }

  /// While `body` runs, the files that stand in `folder` itself are numbered as on a FAT or exFAT volume on macOS: a file of no
  /// bytes has another number than it has with its first byte.
  static func asOnFAT<T>(in folder: URL, while body: () async throws -> T) async rethrows -> T {
    let path = folder.path
    folders.withLock { _ = $0.insert(path) }
    defer { folders.withLock { _ = $0.remove(path) } }
    return try await body()
  }

  /// While `body` runs, the file at `path` has the number of the one at `other`, and is on another volume than that: two disks
  /// that were made alike give their first files the same numbers. It has them wherever it is moved to.
  static func asOnAnotherDisk<T>(
    theFileAt path: String, numberedAs other: String, while body: () async throws -> T
  ) async throws -> T {
    var (its, others) = (stat(), stat())
    try #require(unsafe chmod(path, mark) == 0)
    try #require(unsafe systemsLstat(path, &its) == 0)
    try #require(unsafe systemsLstat(other, &others) == 0)
    let numbers = Numbers(its)
    onAnotherDisk.withLock { $0[numbers] = Numbers(others).number }
    defer { onAnotherDisk.withLock { _ = $0.removeValue(forKey: numbers) } }
    return try await body()
  }

  private static let acts = Mutex<[String: @Sendable () -> Void]>([:])

  /// While `body` runs, `act` is done once, as soon as the system has answered the package's first `lstat` of `path`, and before the asker has the
  /// answer: what another program can do between two looks at one path.
  static func doing<T>(
    _ act: @escaping @Sendable () -> Void, afterTheFirstLookAt path: String,
    while body: () async throws -> T
  ) async rethrows -> T {
    _ = sqliteAsksApart
    acts.withLock { $0[path] = act }
    defer { acts.withLock { _ = $0.removeValue(forKey: path) } }
    return try await body()
  }

  private struct Unanswered {
    let reason: Int32
    let isDue: @Sendable () -> Bool
  }
  private static let unanswered = Mutex<[String: Unanswered]>([:])

  /// While `body` runs, the system does not answer the package's next `lstat` of `path`, or the first for which `isDue` is true: that one fails with
  /// `reason`, and each other one has the system's answer. An issue is recorded where nothing asked.
  static func notAnswering<T>(
    theNextLookAt path: String, by reason: Int32,
    once isDue: @escaping @Sendable () -> Bool = { true }, while body: () async throws -> T
  ) async rethrows -> T {
    _ = sqliteAsksApart
    unanswered.withLock { $0[path] = Unanswered(reason: reason, isDue: isDue) }
    defer {
      if unanswered.withLock({ $0.removeValue(forKey: path) }) != nil {
        Issue.record("no lstat of \(path) came, so the answer of the system was withheld from none")
      }
    }
    return try await body()
  }

  private static let unansweredOfSQLite = Mutex<[String: Int32]>([:])

  /// As `notAnswering(theNextLookAt:by:while:)`, for the next `lstat` by SQLite, which follows the links of a path by it.
  static func notAnsweringSQLite<T>(
    theNextLookAt path: String, by reason: Int32, while body: () async throws -> T
  ) async rethrows -> T {
    _ = sqliteAsksApart
    unansweredOfSQLite.withLock { $0[path] = reason }
    defer {
      if unansweredOfSQLite.withLock({ $0.removeValue(forKey: path) }) != nil {
        Issue.record("no lstat of \(path) by SQLite came, so no answer was withheld")
      }
    }
    return try await body()
  }

  private static func answer(
    ofSQLitesLstat path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
  ) -> Int32 {
    let reason = unansweredOfSQLite.withLock { unanswered in
      unanswered.isEmpty
        ? nil : unsafe unanswered.removeValue(forKey: String(cString: path))
    }
    guard let reason else { return unsafe systemsLstat(path, found) }
    errno = reason
    return -1
  }

  /// Made once, before the first act or answer of a test is kept here: from then on SQLite's `lstat` comes to `answer(ofSQLitesLstat:_:)`, and
  /// the one of this program's name is the package's alone. On macOS both ask by that one name, and SQLite asks first, for each part of a path that
  /// it is given: it took what a test meant for the package's look. On Linux SQLite's C has another name for it, and this holds there as well.
  private static let sqliteAsksApart: Void = {
    let answer: @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<stat>) -> Int32 = {
      unsafe FileNumbers.answer(ofSQLitesLstat: $0, $1)
    }
    let layer = unsafe sqlite3_vfs_find("unix")
    let code = unsafe layer?.pointee.xSetSystemCall(
      layer, "lstat", unsafeBitCast(answer, to: sqlite3_syscall_ptr.self))
    if code != SQLITE_OK {
      Issue.record(
        "SQLite did not take an lstat for its layer of files named unix, and answered \(code.map(String.init) ?? "that it has none"): look at its table aSyscall"
      )
    }
  }()

  private static let unansweredOfAnOpenFile = Mutex<[Numbers: Int32]>([:])

  /// As `notAnswering(theNextLookAt:by:while:)`, for the next `fstat` of the file at `path`, by whomever has it open.
  static func notAnswering<T>(
    theNextFstatOfTheFileAt path: String, by reason: Int32, while body: () async throws -> T
  ) async throws -> T {
    var its = stat()
    try #require(unsafe systemsLstat(path, &its) == 0)
    let numbers = Numbers(its)
    unansweredOfAnOpenFile.withLock { $0[numbers] = reason }
    defer {
      if unansweredOfAnOpenFile.withLock({ $0.removeValue(forKey: numbers) }) != nil {
        Issue.record("no fstat of \(path) came, so the answer of the system was withheld from none")
      }
    }
    return try await body()
  }

  private static func number(aFileOnAnotherDisk found: inout stat) {
    guard found.st_mode & 0o777 == mark else { return }
    let its = Numbers(found)
    guard let number = onAnotherDisk.withLock({ $0[its] }) else { return }
    found.st_ino = .init(number)
    found.st_dev += 1
  }

  private static func number(anEmptyFile found: inout stat) {
    guard found.st_mode & S_IFMT == S_IFREG, found.st_size == 0 else { return }
    let number = found.st_ino
    let isOfOne = folders.withLock { $0 }.contains { folder in
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
      return names.contains { name in
        var other = stat()
        return unsafe systemsLstat(folder + "/" + name, &other) == 0 && other.st_ino == number
      }
    }
    // no file system of a test gives a number this high
    if isOfOne { found.st_ino = number | 1 << 62 }
  }

  fileprivate typealias OfAnOpenFile =
    @convention(c) (Int32, UnsafeMutablePointer<stat>) -> Int32
  fileprivate typealias OfAPath =
    @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<stat>) -> Int32

  /// The system's own, behind this program's.
  private static func systems(_ name: String) -> UnsafeMutableRawPointer? {
    // RTLD_NEXT, a macro Swift is not given
    let found = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -1), name)
    if unsafe found == nil {
      Issue.record("no \(name) of the system was found behind this file's: look at dlsym")
    }
    return unsafe found
  }

  private static let fstatOfTheSystem = unsafe systems("fstat").map {
    unsafe unsafeBitCast($0, to: OfAnOpenFile.self)
  }
  private static let lstatOfTheSystem = unsafe systems("lstat").map {
    unsafe unsafeBitCast($0, to: OfAPath.self)
  }
  private static func systemsLstat(
    _ path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
  ) -> Int32 {
    unsafe lstatOfTheSystem?(path, found) ?? -1
  }

  fileprivate static func answer(ofFstat file: Int32, _ found: UnsafeMutablePointer<stat>) -> Int32
  {
    let answer = unsafe fstatOfTheSystem?(file, found) ?? -1
    if answer == 0 {
      let numbers = unsafe Numbers(found.pointee)
      let reason = unansweredOfAnOpenFile.withLock { unanswered in
        unanswered.isEmpty ? nil : unanswered.removeValue(forKey: numbers)
      }
      if let reason {
        errno = reason
        return -1
      }
      unsafe number(aFileOnAnotherDisk: &found.pointee)
      unsafe number(anEmptyFile: &found.pointee)
    }
    return answer
  }
  fileprivate static func answer(
    ofLstat path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
  ) -> Int32 {
    let reason = unanswered.withLock { unanswered -> Int32? in
      guard !unanswered.isEmpty else { return nil }
      let path = unsafe String(cString: path)
      guard unanswered[path]?.isDue() == true else { return nil }
      return unanswered.removeValue(forKey: path)?.reason
    }
    if let reason {
      errno = reason
      return -1
    }
    let answer = unsafe systemsLstat(path, found)
    if answer == 0 {
      unsafe number(aFileOnAnotherDisk: &found.pointee)
      unsafe number(anEmptyFile: &found.pointee)
    }
    let act = acts.withLock { acts in
      acts.isEmpty ? nil : unsafe acts.removeValue(forKey: String(cString: path))
    }
    if let act {
      // the act's own calls set it anew
      let failure = errno
      act()
      errno = failure
    }
    return answer
  }
  fileprivate static func answer(
    ofStat path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
  ) -> Int32 {
    // the same question by another name of the system's, which is there also as this program is loaded
    let answer = unsafe fstatat(AT_FDCWD, path, found, 0)
    if answer == 0 { unsafe number(aFileOnAnotherDisk: &found.pointee) }
    return answer
  }
}

@_cdecl("fstat")
func fstatOfThisTestProgram(_ file: Int32, _ found: UnsafeMutablePointer<stat>) -> Int32 {
  unsafe FileNumbers.answer(ofFstat: file, found)
}

@_cdecl("lstat")
func lstatOfThisTestProgram(
  _ path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
) -> Int32 {
  unsafe FileNumbers.answer(ofLstat: path, found)
}

@_cdecl("stat")
func statOfThisTestProgram(
  _ path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
) -> Int32 {
  unsafe FileNumbers.answer(ofStat: path, found)
}

// the names by which SQLite's C asks there, as it is built for large files; the struct is the same one on 64 bits
#if os(Linux)
  @_cdecl("fstat64")
  func fstat64OfThisTestProgram(_ file: Int32, _ found: UnsafeMutablePointer<stat>) -> Int32 {
    unsafe FileNumbers.answer(ofFstat: file, found)
  }

  @_cdecl("stat64")
  func stat64OfThisTestProgram(
    _ path: UnsafePointer<CChar>, _ found: UnsafeMutablePointer<stat>
  ) -> Int32 {
    unsafe FileNumbers.answer(ofStat: path, found)
  }
#endif
