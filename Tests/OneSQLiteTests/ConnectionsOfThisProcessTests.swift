import CSQLite
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// By an owner of the test's own where values decide, and by that of this process where a database's connections are asked for.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct ConnectionsOfThisProcessTests {
  private typealias Files = ConnectionsOfThisProcess.Files
  private typealias Beside = ConnectionsOfThisProcess.Beside
  private typealias FoundBeside = ConnectionsOfThisProcess.FoundBeside

  private func identity(_ number: UInt64) -> FileIdentity {
    var found = stat()
    found.st_ino = numericCast(number)
    return FileIdentity(found)
  }

  private func path(_ text: String) -> [CChar] { Array(text.utf8CString) }

  /// What decides whether a file beside a path is a connection's: its number where both are known, and its path where one is not. The log of a
  /// FAT volume counts by either, as it has another number once it has its first byte.
  @Test func aFileBesideAPathIsAConnectionsByItsNumberAndByItsPathWhereNoNumberTells() {
    let (its, another) = (identity(7), identity(8))
    let cases: [(its: Beside, found: FoundBeside, isItsAtItsPath: Bool, isItsAtAnotherPath: Bool)] =
      [
        (.notKnown, .nothing, true, false), (.notKnown, .file(another), true, false),
        (.notKnown, .notAnswered, true, false), (.file(its), .nothing, false, false),
        (.file(its), .file(its), true, true), (.file(its), .file(another), false, false),
        (.file(its), .notAnswered, true, false),
        (.fileThatCanChangeItsNumber(its), .nothing, false, false),
        (.fileThatCanChangeItsNumber(its), .file(its), true, true),
        (.fileThatCanChangeItsNumber(its), .file(another), true, false),
        (.fileThatCanChangeItsNumber(its), .notAnswered, true, false),
      ]
    let noFile = identity(1)
    for one in cases {
      for (other, isIts) in [("/a", one.isItsAtItsPath), ("/b", one.isItsAtAnotherPath)] {
        let byItsLog = Files(
          path: path("/a"), database: nil, log: one.its, sharedMemory: .file(noFile))
        #expect(
          byItsLog.isBeside(path(other), log: one.found, sharedMemory: .nothing) == isIts,
          "log: \(one), beside \(other)")
        let byItsSharedMemory = Files(
          path: path("/a"), database: nil, log: .file(noFile), sharedMemory: one.its)
        #expect(
          byItsSharedMemory.isBeside(path(other), log: .nothing, sharedMemory: one.found) == isIts,
          "-shm: \(one), beside \(other)")
      }
    }
  }

  private func at(_ name: String, in folder: URL) -> [CChar] {
    path(folder.appending(path: name).path)
  }

  /// SQLite closes a connection's files before the connection is taken out here, and the system can have given their numbers to new files by
  /// then. An open beside such a file was refused as beside a log of a database that no one had open any more.
  @Test func aFileThatHasTheNumberOfOneThatIsBeingClosedIsNotTakenForThat() async throws {
    try await withScratch { folder in
      try Data("log".utf8).write(to: folder.appending(path: "new.db-wal"))
      guard case .file(let reused) = FileIdentity.beside(at("new.db-wal", in: folder)) else {
        Issue.record("the file just written has no number")
        return
      }
      let its = Files(
        path: path("/gone.db"), database: identity(1), log: .file(reused),
        sharedMemory: .file(identity(2)))
      let owner = ConnectionsOfThisProcess()
      let closing = owner.add(its)
      let new = at("new.db", in: folder)
      #expect(
        owner.first(before: nil, inTheWayOfTheFileAt: new, of: nil)?.files.path == its.path,
        "as long as it is open the log is its own")
      try await withHolds { holds in
        let itsClose = holds.latch()
        let close = holds.task {
          try await onAThreadOfItsOwn {
            owner.remove(closing) {
              do { try itsClose.hold() } catch { Issue.record(error) }
            }
          }
        }
        try await itsClose.waitEntered()
        // two, as each that waits has to be told of the end. By threads that nothing awaits: one that is never told would hold this test for good
        let found = Mutex<[[CChar]?]>([])
        for _ in 0..<2 {
          Thread {
            let other = owner.first(before: nil, inTheWayOfTheFileAt: new, of: nil)
            found.withLock { $0.append(other?.files.path) }
          }.start()
        }
        try await until({ owner.countOfThoseThatWait == 2 }, awaiting: "both opens to wait")
        #expect(found.withLock { $0.isEmpty })
        itsClose.release()
        try await close.value
        try await until({ found.withLock { $0.count } == 2 }, awaiting: "both opens to go on")
        #expect(found.withLock { $0 } == [nil, nil])
      }
      #expect(owner.countOfThoseThatWait == 0)
      #expect(owner.open(before: nil).isEmpty)
    }
  }

  /// Its files are gone from their paths by its own close, and not by a loss.
  @Test func oneThatClosesWhileItsFilesAreLookedAtIsNotToldAsOneThatLostThem() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      try Data("log".utf8).write(to: folder.appending(path: "new.db-wal"))
      guard case .file(let log) = FileIdentity.beside(at("new.db-wal", in: folder)) else {
        Issue.record("the file just written has no number")
        return
      }
      let owner = ConnectionsOfThisProcess()
      let its = folder.appending(path: "test.db").path
      let closing = owner.add(
        Files(path: path(its), database: identity(1), log: .file(log), sharedMemory: .notKnown))
      let looks = Counter()
      let found = await FileNumbers.doing(
        {
          looks.add()
          owner.remove(closing, after: {})
        }, afterTheFirstLookAt: its
      ) {
        owner.first(before: nil, inTheWayOfTheFileAt: at("new.db", in: folder), of: nil)
      }
      #expect(looks.now == 1)
      #expect(found?.look == nil)
    }
  }

  /// One that is on the same file is in the way by its log alone, and only where that is known to be another.
  @Test func oneOnTheSameFileIsInTheWayWhereTheLogBesideThePathIsKnownToBeAnother() {
    let cases: [(its: Beside, found: FoundBeside, isAnother: Bool)] = [
      (.notKnown, .nothing, false), (.notKnown, .file(identity(8)), false),
      (.file(identity(7)), .nothing, true), (.file(identity(7)), .file(identity(8)), true),
      (.file(identity(7)), .file(identity(7)), false), (.file(identity(7)), .notAnswered, false),
      (.fileThatCanChangeItsNumber(identity(7)), .nothing, true),
      (.fileThatCanChangeItsNumber(identity(7)), .file(identity(8)), false),
      (.fileThatCanChangeItsNumber(identity(7)), .notAnswered, false),
    ]
    for one in cases {
      let files = Files(
        path: path("/a"), database: identity(1), log: one.its, sharedMemory: .file(identity(2)))
      #expect(files.hasAnotherLog(than: one.found) == one.isAnother, "\(one)")
    }
  }

  /// A number that can change says nothing of a log that is not there: by whichever number it is known, a second open would make another.
  @Test func oneOnTheSameFileWhoseDeletedLogCouldChangeItsNumberIsInTheWay() async throws {
    try await withScratch { folder in
      let owner = ConnectionsOfThisProcess()
      let path = at("test.db", in: folder)
      _ = owner.add(
        Files(
          path: path, database: identity(1), log: .fileThatCanChangeItsNumber(identity(7)),
          sharedMemory: .file(identity(2))))
      let found = owner.first(before: nil, inTheWayOfTheFileAt: path, of: identity(1))
      #expect(found?.isOnTheSameFile == true)
      #expect(found?.files.path == path)
      #expect(found?.look.lost.map(\.kind) == SQLiteLostFile.Kind.allCases)
    }
  }

  /// Another file was at the path for a moment as the open looked which one it has. The open found it at its path in the end, and a second open of the same
  /// file was refused as beside the log of another database.
  @Test func aDatabaseForWhoseFileAnotherStoodForAMomentAsItWasOpenedCanBeOpenedASecondTime()
    async throws
  {
    try await withScratch { folder in
      try requireVFSByFileName()
      let folder = URL(filePath: try realPath(folder))
      let path = folder.appending(path: VFSByFileName.actedOnBeforeItsFirstLock).path
      let (away, other) = (
        folder.appending(path: "away").path, folder.appending(path: "other").path
      )
      try Data(repeating: 7, count: 4096).write(to: URL(filePath: other))
      let made = try SQLiteDatabase(path: path, file: .mustBeNew)
      try await made.write { tx in
        try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
      }
      try await made.closeWithEveryFileThere()
      let (left, back) = (Counter(), Counter())
      VFSByFileName.once(in: folder) {
        back.add()
        return unsafe rename(path, other) == 0 && rename(away, path) == 0 ? SQLITE_OK : SQLITE_IOERR
      }
      let db = try await FileNumbers.doing(
        {
          left.add()
          _ = unsafe rename(path, away) == 0 && rename(other, path) == 0
        }, afterTheFirstLookAt: path
      ) { try SQLiteDatabase(path: path, file: .mustExist) }
      #expect(left.now == 1)
      #expect(back.now == 1)
      let its = ConnectionsOfThisProcess.ofThisProcess.open(before: nil).map(\.files)
        .filter { $0.path == self.path(path) }
      #expect(its.count == db.readerCount + 1)
      #expect(its.allSatisfy { $0.database != nil })
      let second = try SQLiteDatabase(path: path, file: .mustExist)
      try await second.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
      try await second.closeWithEveryFileThere()
      try await db.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: path) == [1, 2])
    }
  }

  /// Of two opens side by side, neither of whose logs is known, one alone is refused.
  @Test func theLaterOfTwoOpensAtOnePathFindsTheEarlierAndNotTheOtherWayRound() async throws {
    try await withScratch { folder in
      let owner = ConnectionsOfThisProcess()
      let path = at("test.db", in: folder)
      let earlier = owner.add(Files(path: path, database: identity(1)))
      let later = owner.add(Files(path: path, database: identity(2)))
      #expect(owner.first(before: earlier, inTheWayOfTheFileAt: path, of: identity(1)) == nil)
      #expect(
        owner.first(before: later, inTheWayOfTheFileAt: path, of: identity(2))?.files.database
          == identity(1))
      #expect(
        owner.first(before: later, inTheWayOfTheFileAt: path, of: identity(1)) == nil,
        "one on the same file")
      #expect(
        owner.first(before: later, inTheWayOfTheFileAt: path, of: nil)?.files.database
          == identity(1), "it is not known to be on the same file")
      let unknown = ConnectionsOfThisProcess()
      _ = unknown.add(Files(path: path, database: nil))
      #expect(
        unknown.first(before: nil, inTheWayOfTheFileAt: path, of: nil) != nil,
        "two that know no number are not known to be on one file")
      let elsewhere = at("other.db", in: folder)
      #expect(owner.first(before: later, inTheWayOfTheFileAt: elsewhere, of: identity(2)) == nil)
    }
  }

  /// A number that does not tell is no loss: the look says that it does not know.
  @Test func aLookByValuesSaysNoMoreThanItKnows() async throws {
    try await withScratch { folder in
      for name in ["test.db", "test.db-wal"] {
        try Data(name.utf8).write(to: folder.appending(path: name))
      }
      guard case .file(let file) = FileIdentity.beside(at("test.db", in: folder)),
        case .file(let log) = FileIdentity.beside(at("test.db-wal", in: folder))
      else {
        Issue.record("the files just written have no numbers")
        return
      }
      let its = at("test.db", in: folder)
      func lost(_ kind: SQLiteLostFile.Kind, _ end: String, _ loss: SQLiteLostFile.Loss)
        -> SQLiteLostFile
      { SQLiteLostFile(kind, path: folder.appending(path: "test.db" + end).path, loss: loss) }
      let gone = lost(.sharedMemory, "-shm", .missing)
      #expect(
        Files(path: its, database: file, log: .file(log), sharedMemory: .file(identity(1))).look()
          == SQLiteLookForLostFiles(lost: [gone], notAnswered: []))
      #expect(
        Files(path: its, database: identity(1), log: .file(identity(1)), sharedMemory: .notKnown)
          .look()
          == SQLiteLookForLostFiles(
            lost: [lost(.database, "", .replaced), lost(.log, "-wal", .replaced)],
            notAnswered: [.sharedMemory]))
      #expect(
        Files(
          path: its, database: nil, log: .fileThatCanChangeItsNumber(identity(1)),
          sharedMemory: .file(identity(1))
        ).look()
          == SQLiteLookForLostFiles(lost: [gone], notAnswered: [.database, .log]))
    }
  }

  @Test func aDatabasesConnectionsAreKnownWithTheirFilesUntilItIsClosed() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let owner = ConnectionsOfThisProcess.ofThisProcess
      let db = try await freshDatabase(folder)
      let its = at("test.db", in: folder)
      #expect(owner.count(at: its) == db.readerCount + 1)
      let files = owner.open(before: nil).map(\.files).filter { $0.path == its }
      for one in files {
        #expect(one.database.map { .file($0) } == FileIdentity.beside(its))
        #expect(one.look() == SQLiteLookForLostFiles(lost: [], notAnswered: []))
      }
      try await db.closeWithEveryFileThere()
      #expect(owner.count(at: its) == 0)
    }
  }

  @Test func aRefusedOpenIsNotAmongTheOpenOnes() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      try Data(repeating: 7, count: 4096).write(to: folder.appending(path: "none.db"))
      #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: folder.appending(path: "none.db").path, file: .mustExist)
      }
      #expect(
        ConnectionsOfThisProcess.ofThisProcess.count(at: at("none.db", in: folder)) == 0)
    }
  }

  /// Another file stood at the path as the open looked which one it has, so it does not know, and the other database is whole again as the open
  /// asks what is beside the file. No file of that one is lost then, and the error says nothing of one.
  @Test func anOpenThatDoesNotKnowItsOwnFileIsRefusedAsOneWhoseFileWasReplaced() async throws {
    try await withScratch { folder in
      try requireVFSByFileName()
      let folder = URL(filePath: try realPath(folder))
      let path = folder.appending(path: VFSByFileName.actedOnBeforeItsFirstLock).path
      let (away, other) = (
        folder.appending(path: "away").path, folder.appending(path: "other").path
      )
      try Data(repeating: 7, count: 4096).write(to: URL(filePath: other))
      let db = try SQLiteDatabase(path: path, file: .mustBeNew)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
      }
      let acts = Counter()
      VFSByFileName.once(in: folder) {
        acts.add()
        return unsafe rename(path, other) == 0 && rename(away, path) == 0 ? SQLITE_OK : SQLITE_IOERR
      }
      let refused = await FileNumbers.doing(
        { _ = unsafe rename(path, away) == 0 && rename(other, path) == 0 },
        afterTheFirstLookAt: path
      ) {
        #expect(throws: SQLiteError.self) { _ = try SQLiteDatabase(path: path, file: .mustExist) }
      }
      #expect(acts.now == 1)
      guard case .cannotOpen(_, _, let failure) = refused else {
        Issue.record("the open threw \(refused as Any), want SQLiteError.cannotOpen")
        return
      }
      #expect(failure.filesChangedDuringTheOpen != nil)
      #expect(try await db.lostFiles() == [])
      let rows: [Int64] = try await db.read { tx in try tx.values("SELECT \"x\" FROM \"t\"") }
      #expect(rows == [1])
      try await db.closeWithEveryFileThere()
    }
  }
}
