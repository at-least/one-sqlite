import Foundation
import OneSQLiteTesting
import TestSupport
import Testing

@testable import OneSQLite

/// What becomes of the log at a commit whose files are lost once the look at the end of its body has been made: `write` looks no later. No
/// frame of the log is written over, and an emptied file gets none of it.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct LogAfterALossTests {
  private static func size(_ path: String) throws -> Int {
    try #require(
      try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
    ).intValue
  }

  private static func write(_ word: String, into db: SQLiteDatabase) async throws {
    try await db.writePastTheRefusal { tx in
      try tx.execute("INSERT INTO \"n\" (\"body\") VALUES (\(word))")
    }
  }

  /// It is told as gone from its path, and not as emptied.
  @Test func aFileThatWasMovedAndEmptiedGetsNoPageOfTheLog() async throws {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
      try #require(unsafe truncate(path + ".moved", 0) == 0)
      try await Self.write("later", into: db)
      #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
      #expect(try Self.size(path + ".moved") == 0)
      await db.closeGivingUpLostFiles()
    }
  }

  enum Known: CaseIterable { case aLogThatCameBack, aFileThatCameBack }

  /// Which connection saw the loss.
  enum Look: CaseIterable {
    case ofTheDatabase, ofAReader, ofTheWriter

    func lostFiles(of db: SQLiteDatabase) async throws -> [SQLiteLostFile] {
      switch self {
      case .ofTheDatabase: try await db.lostFiles()
      case .ofAReader: try await db.readToRescueRows { tx in try tx.lostFiles() }
      case .ofTheWriter: try await db.readToRescueRowsByTheWriter { tx in try tx.lostFiles() }
      }
    }
  }

  /// Once the whole log is in the file, a write begins it anew and writes over its first frames, but not where a loss is known.
  @Test(arguments: Known.allCases, Look.allCases)
  func noCommitBeginsTheLogAnewOverWhatItHasOnceAFileWasAway(_ known: Known, _ look: Look)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      func log() throws -> Data { try Data(contentsOf: URL(filePath: path + "-wal")) }
      let away = known == .aLogThatCameBack ? path + "-wal" : path
      try FileManager.default.moveItem(atPath: away, toPath: path + ".away")
      #expect(try await look.lostFiles(of: db).count == 1)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: away)
      let before = try log()
      try await Self.write("later", into: db)
      let after = try log()
      #expect(after.count > before.count)
      #expect(after.prefix(before.count) == before)
      let looks = try #require(db.lossMet).looks
      #expect(looks.count == 2, "by the look before the log begins anew")
      await db.closeGivingUpLostFiles()
    }
  }

  /// SQLite copies nothing meanwhile, and all that it did not copy once the system answers again.
  @Test func theLogIsNotCopiedWhileTheSystemDoesNotSayHowLongTheFileIs() async throws {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      try await refusingTheLookForLostFiles(on: db) {
        let before = try Data(contentsOf: URL(filePath: path))
        try await Self.write("later", into: db)
        #expect(try Data(contentsOf: URL(filePath: path)) == before)
      }
      #expect(try await LongLogThatWasCopied.words(inTheFileAlone: path) == ["from before"])
      try await Self.write("last", into: db)
      #expect(
        try await LongLogThatWasCopied.words(inTheFileAlone: path) == [
          "from before", "later", "last",
        ])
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
      let (db, path) = try await LongLogThatWasCopied.database(folder)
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
        #expect(try await LongLogThatWasCopied.words(inTheFileAlone: file) == all)
      }
      await db.closeGivingUpLostFiles()
    }
  }

  /// A log that was found again can be deleted once more, for good: so SQLite goes on copying it, though the file can have come back with what
  /// another program wrote.
  @Test func whatIsWrittenBehindALongLogIsInTheFileAlsoOnceTheLogWasFoundAgain() async throws {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      let log = path + "-wal"
      try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
      #expect(try await db.lostFiles().map(\.kind) == [.log])
      try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
      #expect(try await db.lostFiles() == [])
      try await Self.write("later", into: db)
      try FileManager.default.removeItem(atPath: log)
      #expect(
        try await LongLogThatWasCopied.words(inTheFileAlone: path) == ["from before", "later"])
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func theLogOfAnEmptiedFileKeepsEveryRowAndTheLossStaysTold() async throws {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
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
      #expect(
        try await db.readToRescueRowsByTheWriter(LongLogThatWasCopied.words)
          == ["from before", "first", "second", "third"])
      #expect(await db.close() == .stillOpen(lossMet: lossMet(afterLooksThatNamed: [emptied])))
      await db.closeGivingUpLostFiles()

      // from the log alone, as the memory of a connection can give a row that the log lacks. iOS starts no other program
      #if !os(iOS)
        for name in ["kept", "copy"] {
          try FileManager.default.createDirectory(
            at: folder.appending(path: name), withIntermediateDirectories: false)
        }
        try log().write(to: folder.appending(path: "kept/app.db-wal"))
        for command in try commandsThatMakeAFileOfTheLog.map(commandOfREADME) {
          _ = try await shell(command, in: folder)
        }
        let words = try await shell(
          "sqlite3 copy/app.db 'SELECT \"body\" FROM \"n\" ORDER BY \"id\"'", in: folder)
        #expect(words == "from before\nfirst\nsecond\nthird\n")
      #endif
    }
  }
}
