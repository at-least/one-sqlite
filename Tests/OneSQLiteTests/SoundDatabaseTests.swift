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
      let loss = await db.readers.afterTheCalls { connection in
        Result { try connection.lossByWhatItsLogHolds(at: Array((path + "-wal").utf8CString)) }
      }
      #expect(try loss?.get() == .some(nil))
      #expect(done.list == ["the log was emptied"])
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  /// 6 MB of rows, for a sort and a copy of which SQLite writes files and reads them again.
  private static func databaseOfManyRows(_ folder: URL) async throws -> SQLiteDatabase {
    try requireVFSByFileName()
    let db = try await freshDatabase(folder, readers: 1)
    try await db.write { tx in
      try tx.execute(
        "CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT NOT NULL) STRICT")
      try tx.execute("CREATE INDEX \"i\" ON \"n\" (\"body\")")
      try tx.execute(
        """
        WITH RECURSIVE "c" ("i") AS (SELECT 1 UNION ALL SELECT "i" + 1 FROM "c" WHERE "i" < 10000)
        INSERT INTO "n" ("body") SELECT hex(randomblob(300)) FROM "c"
        """)
    }
    return db
  }

  private static func sort(
    _ db: SQLiteDatabase, whereTemporaryFilesGive what: VFSByFileName.GivesBack
  ) async throws -> Int64 {
    try await db.read { tx in
      VFSByFileName.temporaryFilesOfThisThread(give: what)
      defer { VFSByFileName.temporaryFilesOfThisThread(give: nil) }
      return try tx.oneValue(
        "SELECT sum(\"r\") FROM (SELECT row_number() OVER (ORDER BY \"body\" || 'x') AS \"r\" FROM \"n\")"
      )
    }
  }

  /// The same code as of a page that is gone from the log.
  @Test func aTemporaryFileThatIsShorterThanItWasWrittenDoesNotMarkTheDatabase() async throws {
    try await withScratch { folder in
      let db = try await Self.databaseOfManyRows(folder)
      let met = await #expect(throws: SQLiteError.self) {
        try await Self.sort(db, whereTemporaryFilesGive: .lessThanWasWritten)
      }
      guard case .failed(let failure) = met else {
        Issue.record(
          "Self.sort(db, whereTemporaryFilesGive: .lessThanWasWritten) threw \(String(describing: met)), wanted SQLiteError.failed"
        )
        return
      }
      #expect(failure.extendedCode == 522)
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  enum NotItsOwn: CaseIterable { case temporaryFile, copy }

  /// SQLite does not say of which file it is, so it counts: what a program does then loses no row.
  @Test(arguments: NotItsOwn.allCases)
  func anotherFileOfSQLitesThatIsMalformedMarksTheDatabaseAndNoRowIsLost(_ malformed: NotItsOwn)
    async throws
  {
    try await withScratch { folder in
      let db = try await Self.databaseOfManyRows(folder)
      await #expect(throws: SQLiteError.self) {
        switch malformed {
        case .temporaryFile: _ = try await Self.sort(db, whereTemporaryFilesGive: .otherBytes)
        case .copy:
          try await db.writeCopy(
            to: folder.appending(path: VFSByFileName.givesBackOtherBytes).path)
        }
      }
      let answer = await db.close()
      guard case .stillOpenAsAFileIsDamaged = answer else {
        Issue.record(
          "db.close() gave \(answer), wanted .stillOpenAsAFileIsDamaged: where SQLite says by now which file is malformed, mend what emptyWriteAheadLog() says of this too"
        )
        return
      }
      await db.closeGivingUpLostFiles()
      let anew = try SQLiteDatabase(
        path: folder.appending(path: "test.db").path, file: .mustExist)
      #expect(try await anew.read { try $0.oneValue("SELECT count(*) FROM \"n\"") as Int } == 10000)
      #expect(try await Self.closeOnceEmptied(anew) == .closed)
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
      try await db.closeThatAFileFoundDamagedHoldsUp()
      await db.closeGivingUpLostFiles()
      close(file)
    }
  }
}
