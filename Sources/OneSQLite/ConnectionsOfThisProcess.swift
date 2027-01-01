import Dispatch
import Foundation
import Synchronization

/// The connections that this process has open through this package, each with the files that it has, from right after SQLite has opened the
/// database's file until it has closed it: the one place that knows them, for an open to see that a log or a `-shm` file beside its path is of
/// another database that is open here. SQLite cannot see that. It knows a database by the number of its own file alone, and the system tells a
/// process of no lock of its own, so beside another file it takes them for what a killed program has left: it cuts the `-shm` file, and its close
/// copies the log into the other file and deletes it. Nor does it see that the log of a file that it has open already was deleted: it has one index
/// of the log for a file and a process, and makes a second log by it.
///
/// There are as many here as are open, five for a database, and those of a database that stays open until the process ends stay here too.
final class ConnectionsOfThisProcess: Sendable {
  /// What a connection knows of its log or of its `-shm` file.
  enum Beside: Hashable, Sendable {
    /// Not opened yet, or not known by a number: it is, or will be, what is at its path.
    case notKnown
    case file(FileIdentity)
    /// A log whose number changes with its first byte (`FileIdentity.changesWithTheFirstByte(at:)`): the one at its path can be it by another.
    case fileThatCanChangeItsNumber(FileIdentity)
  }

  struct Files: Sendable {
    /// Its bytes and the 0 that ends them, as SQLite has it, each link followed.
    let path: [CChar]
    /// Nil where it was not at its path once SQLite had opened it, until `note(_:database:)`.
    var database: FileIdentity?
    var log = Beside.notKnown
    var sharedMemory = Beside.notKnown

    var pathOfTheLog: [CChar] { FileLayer.path("-wal", beside: path) }
    var pathOfTheSharedMemory: [CChar] { FileLayer.path("-shm", beside: path) }

    /// Whether what is beside the file at `other` is, or can be, this connection's. `log` and `sharedMemory`: what was found there after the
    /// files of this one were taken from `open(before:)`, so that what it has opened since was there to be found.
    func isBeside(_ other: [CChar], log: FoundBeside, sharedMemory: FoundBeside) -> Bool {
      let isSamePath = other == path
      return Self.can(self.log, be: log, isSamePath: isSamePath)
        || Self.can(self.sharedMemory, be: sharedMemory, isSamePath: isSamePath)
    }

    /// Whether what was found beside another connection on the same file is known not to be this one's log. The two would write into two logs by
    /// one index, and neither log has every row then. One that changes its number can be the one found, by another number, but not
    /// where nothing was found. The `-shm` file is not asked for: SQLite opens it once for a file and a process.
    func hasAnotherLog(than found: FoundBeside) -> Bool {
      switch (log, found) {
      case (.file, .nothing), (.fileThatCanChangeItsNumber, .nothing): true
      case (.file(let its), .file(let there)): its != there
      case (.fileThatCanChangeItsNumber, .file), (.notKnown, _), (_, .notAnswered): false
      }
    }

    private static func can(_ its: Beside, be found: FoundBeside, isSamePath: Bool) -> Bool {
      switch (its, found) {
      case (.notKnown, _): isSamePath
      case (.file, .nothing), (.fileThatCanChangeItsNumber, .nothing): false
      case (.file, .notAnswered), (.fileThatCanChangeItsNumber, .notAnswered): isSamePath
      case (.file(let its), .file(let there)): its == there
      case (.fileThatCanChangeItsNumber(let its), .file(let there)): its == there || isSamePath
      }
    }
  }

  /// What is at the path of a log or a `-shm` file, behind the links there, as SQLite opens it.
  enum FoundBeside: Hashable, Sendable {
    case nothing
    case file(FileIdentity)
    case notAnswered
  }

  struct Connection: Sendable {
    /// By the order in which they were opened, which no two share.
    let number: UInt64
    var files: Files
    /// SQLite can have closed its files by now, and the system can have given their numbers to new files.
    var isClosing = false
  }

  private struct State {
    var connections: [UInt64: Connection] = [:]
    var opened: UInt64 = 0
    /// Of the opens that wait for the close of a connection, by its number: each is signalled once, as that one is taken out.
    var waiting: [UInt64: [DispatchSemaphore]] = [:]
  }

  // one-owner: synchronous-caller: an open blocks its caller and a connection is closed on the thread of its lane or in the deinit of what let it go, and none of them can await an owner. No call of the system is made with it held
  private let state = Mutex(State())

  static let ofThisProcess = ConnectionsOfThisProcess()

  /// Adds the connection, and returns its number.
  func add(_ files: Files) -> UInt64 {
    state.withLock { state in
      state.opened += 1
      state.connections[state.opened] = Connection(number: state.opened, files: files)
      return state.opened
    }
  }

  /// Those that were added before the one of this number, and nil of every one, in the order in which they were opened. So of two opens side by
  /// side the later finds the earlier, whose log is not known by then, and the earlier is not refused for the later.
  func open(before number: UInt64?) -> [Connection] {
    state.withLock { $0.connections.values.filter { $0.number < number ?? .max } }
      .sorted { $0.number < $1.number }
  }

  func note(_ number: UInt64, log: Beside, sharedMemory: Beside) {
    state.withLock {
      $0.connections[number]?.files.log = log
      $0.connections[number]?.files.sharedMemory = sharedMemory
    }
  }

  /// For one whose file was not known to be its own as it was added, and is by now.
  func note(_ number: UInt64, database: FileIdentity) {
    state.withLock { $0.connections[number]?.files.database = database }
  }

  /// Has SQLite close it, by `itsClose`. It stays here meanwhile, as that close can still copy its log and delete it, and is marked, as SQLite can
  /// have closed its files by then. The opens that wait for its end go on then.
  func remove(_ number: UInt64, after itsClose: () -> Void) {
    state.withLock { $0.connections[number]?.isClosing = true }
    itsClose()
    let waiting = state.withLock { state in
      state.connections.removeValue(forKey: number)
      return state.waiting.removeValue(forKey: number) ?? []
    }
    for one in waiting { one.signal() }
  }

  /// What one connection has, and what was found of it while it was open.
  struct Found: Sendable {
    let files: Files
    let look: SQLiteLookForLostFiles
    /// It is on the file that was to be opened, and has another log than the one there.
    let isOnTheSameFile: Bool
  }

  /// The first of `open(before:)` beside which the file at `path` is not to be opened, whose number is `database`: nil where it is not known. It has
  /// the log or the `-shm` file that is beside that file, or can have it, and is on another file; or it is on that file, by another log. What is
  /// put beside the file after this is not seen.
  ///
  /// It is known to be open still once its files were looked at: one that was closed in between has left its numbers to any new file, and has
  /// deleted its log without a loss. Where one is being closed, this waits for the end of that, for which SQLite waits for no lock, and asks anew.
  func first(before number: UInt64?, inTheWayOfTheFileAt path: [CChar], of database: FileIdentity?)
    -> Found?
  {
    while true {
      let others = open(before: number)
      guard !others.isEmpty else { return nil }
      let log = FileIdentity.beside(FileLayer.path("-wal", beside: path))
      let sharedMemory = FileIdentity.beside(FileLayer.path("-shm", beside: path))
      func isOnTheSameFile(_ other: Connection) -> Bool {
        database != nil && other.files.database == database
      }
      guard
        let other = others.first(where: {
          isOnTheSameFile($0)
            ? $0.files.hasAnotherLog(than: log)
            : $0.files.isBeside(path, log: log, sharedMemory: sharedMemory)
        })
      else { return nil }
      let look = other.files.look()
      switch now(other.number) {
      case .isOpen:
        return Found(files: other.files, look: look, isOnTheSameFile: isOnTheSameFile(other))
      case .isBeingClosed(let end): end.wait()
      case .isClosed: break
      }
    }
  }

  private enum Now {
    case isOpen
    /// Signalled at the end of its close.
    case isBeingClosed(DispatchSemaphore)
    case isClosed
  }

  /// The semaphore is noted in the same hold of the lock as finds the connection there, so its end cannot come in between and be missed.
  private func now(_ number: UInt64) -> Now {
    state.withLock { state in
      guard let connection = state.connections[number] else { return .isClosed }
      guard connection.isClosing else { return .isOpen }
      let end = DispatchSemaphore(value: 0)
      state.waiting[number, default: []].append(end)
      return .isBeingClosed(end)
    }
  }

  /// For a test: how many opens wait for the end of a close.
  var countOfThoseThatWait: Int {
    state.withLock { $0.waiting.values.reduce(0) { $0 + $1.count } }
  }

  /// For a test: how many are open whose file has this path.
  func count(at path: [CChar]) -> Int {
    state.withLock { $0.connections.values.count { $0.files.path == path } }
  }
}

extension ConnectionsOfThisProcess.Files {
  /// What one question for each of the three finds of them at their paths, as a look for lost files does. It is made by an open, on another
  /// thread than the connection's, so SQLite is asked nothing: where a number does not tell, the file is one that the look has no answer of.
  func look() -> SQLiteLookForLostFiles {
    var lost: [SQLiteLostFile] = []
    var notAnswered: [SQLiteLostFile.Kind] = []
    func ask(_ kind: SQLiteLostFile.Kind, _ its: ConnectionsOfThisProcess.Beside, at path: [CChar])
    {
      guard let found = try? FileIdentity.Look(at: path) else { return notAnswered.append(kind) }
      switch (its, found.file) {
      case (.file(let its), let there?) where its == there: return
      case (.fileThatCanChangeItsNumber(let its), let there?):
        if its != there { notAnswered.append(kind) }
      case (.notKnown, _?): notAnswered.append(kind)
      default:
        // nothing is there or a link, which a file that was not opened yet is not lost by
        if its == .notKnown, kind != .database { return notAnswered.append(kind) }
        lost.append(
          SQLiteLostFile(kind, path: FileLayer.text(of: path), loss: found.lossOfAnother))
      }
    }
    ask(.database, database.map { .file($0) } ?? .notKnown, at: path)
    ask(.log, log, at: pathOfTheLog)
    ask(.sharedMemory, sharedMemory, at: pathOfTheSharedMemory)
    return SQLiteLookForLostFiles(lost: lost, notAnswered: notAnswered)
  }
}

extension FileIdentity {
  /// Behind the links at the path, as SQLite opens what is beside a database.
  static func beside(_ path: [CChar]) -> ConnectionsOfThisProcess.FoundBeside {
    var found = stat()
    do throws(Reason) {
      try asked { unsafe stat(path, &found) == 0 ? () : nil }
      return .file(FileIdentity(found))
    } catch {
      return NotAnswered(error.number, at: path) == nil ? .nothing : .notAnswered
    }
  }
}
