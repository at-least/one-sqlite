import CSQLite
import Foundation
import OneSQLiteTesting
import TestSupport
import Testing

@testable import OneSQLite

/// Nothing takes the mark of a damaged file from a database before its end (`DamageMet`), so what says nothing of its own file and log must
/// not set it: such a database could never be closed or have its log emptied again.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct SoundDatabaseTests {
  /// The log is emptied first, and the database then closed: a mark refuses each.
  private static func closeOnceEmptied(_ db: SQLiteDatabase) async throws -> SQLiteClose {
    try await db.emptyWriteAheadLog()
    return await db.close()
  }

  /// Empties the log as another program does, in the moment that `once(in:_:)` gives it.
  private static func emptyTheLogOnce(in folder: URL, of path: String) -> Events {
    let done = Events()
    VFSByFileName.once(in: folder) {
      do {
        let other = try unsafe otherConnection(
          path, flags: SQLITE_OPEN_READWRITE, running: "PRAGMA wal_checkpoint(TRUNCATE)")
        unsafe sqlite3_close_v2(other)
        var found = stat()
        done.add(
          unsafe stat(path + "-wal", &found) == 0 && found.st_size == 0
            ? "the log was emptied" : "the log has bytes still")
      } catch { done.add("\(error)") }
      return SQLITE_OK
    }
    return done
  }

  private static func databaseGrownInItsLog(_ folder: URL) async throws -> (
    SQLiteDatabase, path: String
  ) {
    try requireVFSByFileName()
    let path = try realPath(folder) + "/" + VFSByFileName.actedOnBeforeAPartOfItsLogIsRead
    let db = try SQLiteDatabase(path: path, file: .mustBeNew, readers: 1, busyTimeout: .seconds(5))
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"body\" TEXT NOT NULL) STRICT")
      for _ in 0..<100 {
        try tx.execute(
          "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
      }
    }
    return (db, path)
  }

  /// `writeCopy(to:)` counts the pages that the file lacks and looks for them in the log, frame by frame and in no transaction.
  @Test func aLogThatIsEmptiedWhileACopyLooksForPagesInItDoesNotMarkTheDatabase() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseGrownInItsLog(folder)
      let done = Self.emptyTheLogOnce(in: folder, of: path)
      let copy = folder.appending(path: "copy.db").path
      try await db.writeCopy(to: copy)
      #expect(done.list == ["the log was emptied"])
      let copied = try SQLiteDatabase(path: copy, file: .mustExist)
      #expect(try await copied.read { try $0.oneValue("SELECT count(*) FROM \"n\"") as Int } == 100)
      try await copied.closeWithEveryFileThere()
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  /// `lostFiles()` looks so on a FAT or exFAT volume of a Mac alone.
  @Test func aLogThatIsEmptiedWhileItIsComparedWithTheOneAtItsPathDoesNotMarkTheDatabase()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseGrownInItsLog(folder)
      let done = Self.emptyTheLogOnce(in: folder, of: path)
      let isIts = await db.readers.afterTheCalls {
        $0.holdsWhatItsLogHolds(Array((path + "-wal").utf8CString))
      }
      #expect(isIts == true)
      #expect(done.list == ["the log was emptied"])
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  enum OtherFile: CaseIterable {
    /// Its first bytes are none of a database: the package itself refuses it, before SQLite reads it.
    case noDatabase
    /// Its first 16 are, and SQLite refuses it.
    case noDatabaseBehindItsName
    case damaged, damagedWithoutSecureDelete
  }

  /// A body is synchronous, and so is an open: it runs on the thread of the connection that the body has.
  @Test(arguments: OtherFile.allCases, [false, true])
  func anotherDatabaseThatIsOpenedInABodyDoesNotMarkThisOne(_ other: OtherFile, inAWrite: Bool)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder, readers: 1)
      let path = folder.appending(path: "other.db").path
      switch other {
      case .noDatabase:
        try Data(repeating: 0x41, count: 8192).write(to: URL(filePath: path))
      case .noDatabaseBehindItsName, .damaged, .damagedWithoutSecureDelete:
        let made = try SQLiteDatabase(path: path, file: .mustBeNew)
        try await made.write { tx in
          try tx.execute("CREATE TABLE \"n\" (\"body\" TEXT) STRICT")
          try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('n')")
        }
        try await made.closeWithEveryFileThere()
        var bytes = try Data(contentsOf: URL(filePath: path))
        let damaged =
          switch other {
          case .noDatabase, .noDatabaseBehindItsName: 16..<bytes.count
          // of the first page what the open reads by itself is whole
          case .damaged: 100..<bytes.count
          // the page of the table
          case .damagedWithoutSecureDelete: 4096..<bytes.count
          }
        bytes.replaceSubrange(damaged, with: Data(repeating: 0x41, count: damaged.count))
        try bytes.write(to: URL(filePath: path))
      }
      @Sendable func openIt() {
        #expect(throws: SQLiteError.self) {
          if other == .damagedWithoutSecureDelete {
            try executeWithoutSecureDelete("DELETE FROM \"n\"", onDatabaseAt: path)
          } else {
            _ = try SQLiteDatabase(path: path, file: .mustExist)
          }
        }
      }
      if inAWrite {
        try await db.write { tx in
          openIt()
          try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
        }
      } else {
        try await db.read { _ in openIt() }
      }
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  /// What the thread's own connection meets after the open in the same body counts as before it.
  @Test func damageOfThisDatabaseIsMetStillAfterAnotherWasOpenedInTheBody() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder, readers: 1)
      try await db.emptyWriteAheadLog()
      let path = folder.appending(path: "test.db").path
      let other = folder.appending(path: "other.db").path
      try Data(repeating: 0x41, count: 8192).write(to: URL(filePath: other))
      let file = unsafe open(path, O_WRONLY)
      try #require(unsafe pwrite(file, [UInt8](repeating: 0x41, count: 4096), 4096, 4096) == 4096)
      await #expect(throws: SQLiteError.self) {
        try await db.read { tx in
          #expect(throws: SQLiteError.self) { try SQLiteDatabase(path: other, file: .mustExist) }
          _ = try tx.rows("SELECT \"x\" FROM \"t\"")
        }
      }
      guard case .stillOpenAsAFileIsDamaged = await db.close() else {
        Issue.record("db.close() closed a database whose file was damaged")
        return
      }
      await db.closeGivingUpLostFiles()
      close(file)
    }
  }
}
