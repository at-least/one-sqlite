import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// `db.readToRescueRows(_:)` and `db.readToRescueRowsByTheWriter(_:)`, by which README's steps save rows after a loss or damage.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct RescueTests {
  private static let xs: SQL = "SELECT \"x\" FROM \"t\" ORDER BY \"x\""

  /// Both calls, each with a body that only reads.
  private static func bothGive(_ db: SQLiteDatabase) async throws -> [[Int64]] {
    [
      try await db.readToRescueRows { tx in try tx.values(xs) },
      try await db.readToRescueRowsByTheWriter { tx in try tx.values(xs) },
    ]
  }

  @Test func bothGiveTheRowsWhereNothingIsLostAndNothingDamaged() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      #expect(try await Self.bothGive(db) == [[7], [7]])
      try await db.closeWithEveryFileThere()
      let closed = await #expect(throws: SQLiteError.self) { try await Self.bothGive(db) }
      #expect(closed == .closed)
    }
  }

  @Test func bothGiveTheRowsAfterALoss() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      try FileManager.default.removeItem(at: folder.appending(path: "test.db"))
      try #require(try await !db.lostFiles().isEmpty)
      try #require(db.lossMet != nil)
      #expect(try await Self.bothGive(db) == [[7], [7]])
      await db.closeGivingUpLostFiles()
    }
  }

  /// The code 522 ends the transaction inside the body, and 11 does not in each case: the value comes after both.
  @Test(arguments: [Int32(11), 522])
  func aBodyThatCaughtTheErrorOfDamageGivesItsValueAndOneThatThrowsItGivesTheError(
    _ code: Int32
  ) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await letSQLiteFindDamage(extendedCode: code, in: db)
      let caught: @Sendable (SQLiteReadTx) throws -> Int32? = { tx in
        do {
          _ = try tx.values(Self.xs) as [Int64]
          return nil
        } catch SQLiteError.failed(let failure) { return failure.extendedCode }
      }
      #expect(try await db.readToRescueRows { tx in try caught(tx) } == code)
      #expect(try await db.readToRescueRowsByTheWriter { tx in try caught(tx) } == code)
      try #require(db.damageMet != nil)
      // damage is known by now, and both still run their body
      #expect(try await db.readToRescueRows { _ in 1 } == 1)
      #expect(try await db.readToRescueRowsByTheWriter { _ in 1 } == 1)
      for call in [
        { @Sendable in _ = try await db.readToRescueRows { tx in try tx.rows(Self.xs) } },
        { @Sendable in
          _ = try await db.readToRescueRowsByTheWriter { tx in try tx.rows(Self.xs) }
        },
      ] as [@Sendable () async throws -> Void] {
        let thrown = await #expect(throws: SQLiteError.self) { try await call() }
        guard case .failed(let failure)? = thrown else {
          Issue.record("wanted the statement's own .failed, got \(String(describing: thrown))")
          continue
        }
        #expect(failure.extendedCode == code)
        #expect(failure.step == .statement)
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func nothingThatABodyWritesIsKept() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let written = try await db.readToRescueRowsByTheWriter { tx in
        try tx.execute("PRAGMA user_version = 9")
        try tx.execute("CREATE TABLE \"u\" (\"y\" INTEGER) STRICT")
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (8)")
        return try tx.values(Self.xs) as [Int64]
      }
      #expect(written == [8], "the body sees what it wrote")
      let version: Int64 = try await db.read { tx in try tx.oneValue("PRAGMA user_version") }
      #expect(version == 0)
      #expect(try await rowCountOfT(in: db) == 0)
      // the package kept nothing of the table that went either
      let tables: [String] = try await db.write { tx in
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
        return try tx.values("SELECT \"name\" FROM \"sqlite_schema\"")
      }
      #expect(tables == ["t"])
      try await db.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: folder.appending(path: "test.db").path) == [1])
    }
  }

  /// Turns the file of a database into zeros of the same length, by its path: a descriptor of this process that closed would take the locks of
  /// its connections away. No file is lost by it.
  private static func writeZerosOver(_ path: String) throws {
    var found = stat()
    try #require(unsafe stat(path, &found) == 0)
    try #require(unsafe truncate(path, 0) == 0)
    try #require(unsafe truncate(path, found.st_size) == 0)
  }

  /// A database whose row 7 is in its file, with a log that has no page of it.
  private static func databaseWithTheRowInItsFile(_ folder: URL) async throws -> (
    SQLiteDatabase, path: String
  ) {
    let made = try await freshDatabase(folder)
    try await made.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
    try await made.closeWithEveryFileThere()
    let path = try realPath(folder) + "/test.db"
    return (try SQLiteDatabase(path: path, file: .mustExist), path)
  }

  /// A rollback of a transaction that changed nothing takes no page out of the memory of its connection: else the second call would read zeros.
  @Test func aReaderThatAloneHasARowInItsMemoryGivesItAgainAndAgain() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWithTheRowInItsFile(folder)
      // the one that is free is then the same for each call
      try await withReadersHeld(db.readerCount - 1, of: db) {
        #expect(try await db.readToRescueRows { tx in try tx.values(Self.xs) } == [Int64(7)])
        try Self.writeZerosOver(path)
        for _ in 1...3 {
          #expect(try await db.readToRescueRows { tx in try tx.values(Self.xs) } == [Int64(7)])
        }
        await #expect(throws: SQLiteError.self, "the connection that writes never read the row") {
          try await db.readToRescueRowsByTheWriter { tx in _ = try tx.rows(Self.xs) }
        }
        #expect(try await db.readToRescueRows { tx in try tx.values(Self.xs) } == [Int64(7)])
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func theWriterThatAloneHasARowInItsMemoryGivesItAgainAndAgain() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWithTheRowInItsFile(folder)
      let give: @Sendable () async throws -> [Int64] = {
        try await db.readToRescueRowsByTheWriter { tx in try tx.values(Self.xs) }
      }
      #expect(try await give() == [7])
      try Self.writeZerosOver(path)
      for _ in 1...3 { #expect(try await give() == [7]) }
      await #expect(throws: SQLiteError.self, "no reader ever read the row") {
        try await db.readToRescueRows { tx in _ = try tx.rows(Self.xs) }
      }
      #expect(try await give() == [7])
      await db.closeGivingUpLostFiles()
    }
  }
  /// The change is what README's steps make for a long value. It is of the first page, which the rollback takes out of the memory: so a call
  /// that makes the change and reads nothing leaves the next one with the zeros of the file.
  @Test(arguments: [true, false])
  func theChangeOfTheStepsLeavesTheMemoryWithTheCallThatMadeIt(_ readsInTheSameCall: Bool)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseWithTheRowInItsFile(folder)
      _ = try await db.readToRescueRowsByTheWriter { tx in try tx.rows(Self.xs) }
      try Self.writeZerosOver(path)
      let given: [Int64] = try await db.readToRescueRowsByTheWriter { tx in
        try tx.execute("PRAGMA user_version = 0")
        return readsInTheSameCall ? try tx.values(Self.xs) : []
      }
      #expect(given == (readsInTheSameCall ? [7] : []))
      let next = await #expect(throws: SQLiteError.self) {
        try await db.readToRescueRowsByTheWriter { tx in _ = try tx.rows(Self.xs) }
      }
      guard case .failed(let failure) = next else {
        Issue.record("the next call threw \(String(describing: next)), wanted a .failed")
        return
      }
      #expect(failure.message == "file is not a database")
      await db.closeGivingUpLostFiles()
    }
  }
}
