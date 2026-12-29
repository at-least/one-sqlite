import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// A database whose file is emptied once SQLite has copied the whole log into it, as it does by itself after a commit once the log has 1000
/// pages. The pages that were copied are in the log alone then.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct EmptiedFileTests {
  /// One row, and as many pages in the log as SQLite waits for before it copies them, by the last write: each page of the log is in the file.
  /// They are of few pages of the database, so that the connection which writes keeps all of these in its memory, and fails at none.
  static func databaseWhoseLongLogWasCopied(_ folder: URL) async throws -> (
    SQLiteDatabase, path: String
  ) {
    let db = try SQLiteDatabase(
      path: folder.appending(path: "test.db").path, file: .mustBeNew,
      busyTimeout: longerThanPatience)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('from before')")
      try tx.execute("CREATE TABLE \"big\" (\"body\" BLOB) STRICT")
      try tx.execute("INSERT INTO \"big\" (\"body\") VALUES (randomblob(400000))")
    }
    let path = try realPath(folder) + "/test.db"
    // each page has 24 bytes before it in the log
    while try Data(contentsOf: URL(filePath: path + "-wal")).count < 32 + 1000 * (24 + 4096) {
      try await db.write { tx in
        try tx.execute("UPDATE \"big\" SET \"body\" = randomblob(400000)")
      }
    }
    try #require(try await words(inTheFileAlone: path) == ["from before"])
    return (db, path)
  }

  /// Those of the database's file with no log beside it: what is there once every program that has it open was killed.
  private static func words(inTheFileAlone path: String) async throws -> [String] {
    let alone = path + ".alone"
    try FileManager.default.copyItem(atPath: path, toPath: alone)
    let db = try SQLiteDatabase(path: alone, file: .mustExist)
    let words: [String] = try await db.read(words)
    try await db.closeWithEveryFileThere()
    try FileManager.default.removeItem(atPath: alone)
    return words
  }

  private static func words(_ tx: SQLiteReadTx) throws -> [String] {
    try tx.values("SELECT \"body\" FROM \"n\" ORDER BY \"id\"")
  }

  private static func size(_ path: String) throws -> Int {
    try #require(
      try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
    ).intValue
  }

  private static func write(_ word: String, into db: SQLiteDatabase) async throws {
    try await db.write { tx in try tx.execute("INSERT INTO \"n\" (\"body\") VALUES (\(word))") }
  }

  /// It is told as gone from its path, and not as emptied.
  @Test func aFileThatWasMovedAndEmptiedGetsNoPageOfTheLog() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
      try #require(unsafe truncate(path + ".moved", 0) == 0)
      try await Self.write("later", into: db)
      #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
      #expect(try Self.size(path + ".moved") == 0)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aVacuumOfAnEmptiedFileLeavesTheRebuiltDatabaseInTheLogAlone() async throws {
    try await withScratch { folder in
      let db = try SQLiteDatabase(
        path: folder.appending(path: "test.db").path, file: .mustBeNew,
        busyTimeout: longerThanPatience)
      let path = try realPath(folder) + "/test.db"
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      }
      try await Self.write("from before", into: db)
      try #require(unsafe truncate(path, 0) == 0)
      let before = try Data(contentsOf: URL(filePath: path + "-wal"))
      #expect(try await db.vacuum() == false)
      #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .emptied)])
      let after = try Data(contentsOf: URL(filePath: path + "-wal"))
      #expect(after.count > before.count)
      #expect(after.prefix(before.count) == before)
      #expect(try await db.read(Self.words) == ["from before"])
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aVacuumWhileTheSystemDoesNotSayHowLongTheFileIsLeavesTheFileAsItWas() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
      try await refusingTheLookForLostFiles(on: db) {
        let before = try Data(contentsOf: URL(filePath: path))
        #expect(try await db.vacuum() == false)
        #expect(try Data(contentsOf: URL(filePath: path)) == before)
      }
      #expect(try await db.vacuum() == true)
      #expect(try await Self.words(inTheFileAlone: path) == ["from before"])
      try await db.closeWithEveryFileThere()
    }
  }

  /// SQLite copies nothing meanwhile, and all that it did not copy once the system answers again.
  @Test func theLogIsNotCopiedWhileTheSystemDoesNotSayHowLongTheFileIs() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
      try await refusingTheLookForLostFiles(on: db) {
        let before = try Data(contentsOf: URL(filePath: path))
        try await Self.write("later", into: db)
        #expect(try Data(contentsOf: URL(filePath: path)) == before)
      }
      #expect(try await Self.words(inTheFileAlone: path) == ["from before"])
      try await Self.write("last", into: db)
      #expect(try await Self.words(inTheFileAlone: path) == ["from before", "later", "last"])
      try await db.closeWithEveryFileThere()
    }
  }

  enum Lost: CaseIterable { case theLogIsDeleted, theIndexIsDeleted, theFileIsMoved }

  /// By the copy that SQLite makes after each commit then: a program that is killed leaves the rows there.
  @Test(arguments: Lost.allCases)
  func whatIsWrittenBehindALongLogIsInTheFileThatIsWholeWhileAnotherOneIsLost(_ lost: Lost)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
      var file = path
      switch lost {
      case .theLogIsDeleted: try FileManager.default.removeItem(atPath: path + "-wal")
      case .theIndexIsDeleted: try FileManager.default.removeItem(atPath: path + "-shm")
      case .theFileIsMoved:
        file = path + ".moved"
        try FileManager.default.moveItem(atPath: path, toPath: file)
      }
      for (word, all) in [
        ("first", ["from before", "first"]), ("second", ["from before", "first", "second"]),
      ] {
        try await Self.write(word, into: db)
        #expect(try await db.lostFiles().count == 1)
        #expect(try await Self.words(inTheFileAlone: file) == all)
      }
      await db.closeGivingUpLostFiles()
    }
  }

  /// A log that was found again can be deleted once more, for good: so SQLite goes on copying it, though the file can have come back with what
  /// another program wrote.
  @Test func whatIsWrittenBehindALongLogIsInTheFileAlsoOnceTheLogWasFoundAgain() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
      let log = path + "-wal"
      try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
      #expect(try await db.lostFiles().map(\.kind) == [.log])
      try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
      #expect(try await db.lostFiles() == [])
      try await Self.write("later", into: db)
      try FileManager.default.removeItem(atPath: log)
      #expect(try await Self.words(inTheFileAlone: path) == ["from before", "later"])
      await db.closeGivingUpLostFiles()
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    @Test func theLogOfAnEmptiedFileKeepsEveryRowAndTheLossStaysTold() async throws {
      try await withScratch { folder in
        let (db, path) = try await Self.databaseWhoseLongLogWasCopied(folder)
        func log() throws -> Data { try Data(contentsOf: URL(filePath: path + "-wal")) }
        let emptied = SQLiteLostFile(.database, path: path, loss: .emptied)
        try #require(unsafe truncate(path, 0) == 0)
        for word in ["first", "second", "third"] {
          let before = try log()
          try await Self.write(word, into: db)
          #expect(try await db.lostFiles() == [emptied], "after the \(word) write")
          let after = try log()
          #expect(after.count > before.count, "after the \(word) write")
          #expect(after.prefix(before.count) == before, "after the \(word) write")
        }
        #expect(await db.close() == .stillOpen(lossMet: lossMet(afterLooksThatNamed: [emptied])))
        await db.closeGivingUpLostFiles()

        for name in ["kept", "copy"] {
          try FileManager.default.createDirectory(
            at: folder.appending(path: name), withIntermediateDirectories: false)
        }
        try #require(
          FileManager.default.fileExists(atPath: path + "-wal"), "the log is there after the close")
        try log().write(to: folder.appending(path: "kept/app.db-wal"))
        for command in try LogWithoutDatabaseTests.makeAFileOfTheLog.map(commandOfREADME) {
          _ = try await shell(command, in: folder)
        }
        let words = try await shell(
          "sqlite3 copy/app.db 'SELECT \"body\" FROM \"n\" ORDER BY \"id\"'", in: folder)
        #expect(words == "from before\nfirst\nsecond\nthird\n")
      }
    }
  #endif
}
