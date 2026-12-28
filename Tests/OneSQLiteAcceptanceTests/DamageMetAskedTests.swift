import Foundation
import OneSQLite
import TestSupport
import Testing

/// `db.damageMet`, which tells of the damage that calls have met, and does nothing.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct DamageMetAskedTests {
  private static let count: SQL = "SELECT sum(length(\"body\")) FROM \"n\""

  /// 300 rows in the file, on many pages, and one more in the log alone, by which a transaction begins without a word of a file that was cut.
  /// Opened anew, so no connection has read a page of a row, but the writer that of the last.
  private static func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let path = try realPath(folder) + "/test.db"
    let made = try SQLiteDatabase(path: path, file: .mustBeNew)
    try await made.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      for _ in 0..<300 {
        try tx.execute(
          "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
      }
    }
    try await made.closeWithEveryFileThere()
    let db = try SQLiteDatabase(path: path, file: .mustExist)
    try await db.write { tx in try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('last')") }
    return (db, path)
  }

  /// By its last ten pages, which leaves it bytes: `db.lostFiles()` says nothing of it.
  private static func cut(_ path: String) throws {
    var found = stat()
    try #require(unsafe stat(path, &found) == 0)
    try #require(unsafe truncate(path, found.st_size - 10 * 4096) == 0)
  }

  private static func damaged(_ met: SQLiteError?) throws -> SQLiteFailure {
    guard case .failed(let failure)? = met, failure.isOfDamagedFiles else {
      throw TestSupportFailure(
        "db.damageMet gave \(String(describing: met)), wanted the .failed of a damaged file: look at what DamageMet.note(_:) was told"
      )
    }
    return failure
  }

  @Test func aSoundDatabaseHasMetNoneNorHasOneWhoseCallsFailedByAnythingElse() async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      #expect(db.damageMet == nil)
      await #expect(throws: SQLiteError.self) {
        try await db.read { tx in _ = try tx.rows("SELECT \"x\" FROM \"nowhere\"") }
      }
      await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          try tx.execute("INSERT INTO \"n\" (\"id\", \"body\") VALUES (1, 'taken')")
        }
      }
      #expect(try await db.read { tx in try tx.oneValue(Self.count) as Int64 } == 270_004)
      #expect(db.damageMet == nil)
      try await db.closeWithEveryFileThere()
      #expect(db.damageMet == nil)
    }
  }

  /// The words are of the damage alone: the question closed and copied nothing, and refused nothing either.
  @Test func whatACallMetIsToldOnceItHasThrownAndStaysTheSameAfterEachRefusalAndTheClose()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      #expect(db.damageMet == nil, "no call has read it")
      let thrown = await #expect(throws: SQLiteError.self) {
        try await db.read { tx in _ = try tx.oneValue(Self.count) as Int64 }
      }
      let met = try #require(db.damageMet)
      let failure = try Self.damaged(met)
      #expect(failure.extendedCode == (try Self.damaged(thrown)).extendedCode)
      #expect(failure.step == .damageMet)
      #expect(met.openAgain == .notBeforeTheSteps)
      #expect(
        met.description.hasPrefix(
          "SQLite failed (11): a call on this database has met a damaged file: database disk image is malformed, as db.damageMet tells; if something emptied"
        ), "\(met)")
      #expect(met.description.contains("the path they call L is `\(path)-wal`"), "\(met)")
      #expect(!met.description.contains("nothing was"), "\(met)")
      #expect(try await db.lostFiles() == [], "nothing else tells of it")
      try await db.closeThatAFileFoundDamagedHoldsUp()
      #expect(db.damageMet == met)
      await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
      await #expect(throws: SQLiteError.self) { try await db.vacuum() }
      #expect(db.damageMet == met)
      await db.closeGivingUpLostFiles()
      #expect(db.damageMet == met)
    }
  }

  private struct ThrownByTheBody: Error, Equatable { let known: SQLiteError? }

  /// Its caller is told what the body made of it alone.
  @Test(arguments: [true, false])
  func whatABodyCaughtItselfIsToldInsideThatBodyAndAfterIt(_ isAWrite: Bool) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let body: @Sendable (SQLiteReadTx) throws -> Void = { tx in
        do {
          _ = try tx.oneValue(Self.count) as Int64
        } catch { throw ThrownByTheBody(known: db.damageMet) }
      }
      let thrown = await #expect(throws: ThrownByTheBody.self) {
        if isAWrite {
          try await db.write { tx in try body(tx) }
        } else {
          try await db.read(body)
        }
      }
      _ = try Self.damaged(thrown?.known)
      #expect(db.damageMet == thrown?.known)
      await db.closeGivingUpLostFiles()
    }
  }

  private struct Past {
    /// The code of the error that the body caught, or what its read gave.
    let caught: [String]
    let thrown: SQLiteError?
    /// Of the row that the body wrote, where it can write.
    let rowsKept: Int64
  }

  /// A call whose body catches the error of its read of every page, and returns.
  private static func past(aBodyThatCatchesIn isAWrite: Bool, of db: SQLiteDatabase) async throws
    -> Past
  {
    let caught = Events()
    let reading: @Sendable (SQLiteReadTx) -> Int = { tx in
      do { caught.add("read \(try tx.oneValue(Self.count) as Int64)") } catch {
        if case .failed(let failure)? = error as? SQLiteError {
          caught.add("\(failure.extendedCode)")
        } else {
          caught.add("\(error)")
        }
      }
      return 7
    }
    var thrown: SQLiteError?
    do {
      if isAWrite {
        _ = try await db.write { tx in
          // the first page of rows has it, which no test here cuts off
          try tx.execute("INSERT INTO \"n\" (\"id\", \"body\") VALUES (0, 'new')")
          return reading(tx)
        }
      } else {
        _ = try await db.read(reading)
      }
    } catch let error as SQLiteError { thrown = error }
    let kept: SQL = "SELECT count(*) FROM \"n\" WHERE \"id\" = 0"
    return Past(
      caught: caught.list, thrown: thrown,
      rowsKept: try await db.read { tx in try tx.oneValue(kept) })
  }

  @Test(arguments: [true, false])
  func aBodyThatCaughtTheCode11AndReturnedIsRefusedAtTheCommitAndNothingOfItIsKept(
    _ isAWrite: Bool
  ) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let past = try await Self.past(aBodyThatCatchesIn: isAWrite, of: db)
      #expect(past.caught == ["11"])
      let failure = try Self.damaged(past.thrown)
      #expect(failure.extendedCode == 11)
      #expect(failure.step == .commit)
      #expect(past.rowsKept == 0)
      #expect(try Self.damaged(db.damageMet).extendedCode == 11)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The code 522, of a log that was cut: SQLite ends the transaction itself, so there is none to commit.
  @Test(arguments: [true, false])
  func aBodyThatCaughtTheCode522AndReturnedIsRefusedTooAndNothingOfItIsKept(_ isAWrite: Bool)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      // of another connection, as the writer of `db` would have the page of its own write in memory, and read no log
      let other = try SQLiteDatabase(path: path, file: .mustExist)
      try await other.write { tx in
        try tx.execute("UPDATE \"n\" SET \"body\" = 'x' WHERE \"id\" = 300")
      }
      try #require(unsafe truncate(path + "-wal", 100) == 0)
      let past = try await Self.past(aBodyThatCatchesIn: isAWrite, of: db)
      #expect(past.caught == ["522"])
      if isAWrite {
        #expect(past.thrown == .rolledBack(sql: nil))
      } else if case .failed(let failure)? = past.thrown {
        #expect(failure.extendedCode == 1)
        #expect(failure.step == .commit)
      } else {
        Issue.record(
          "the read threw \(String(describing: past.thrown)), wanted the .failed of the commit")
      }
      #expect(past.rowsKept == 0)
      #expect(try Self.damaged(db.damageMet).extendedCode == 522)
      await other.closeGivingUpLostFiles()
      await db.closeGivingUpLostFiles()
    }
  }

  /// The code 267, of an index that a write mends.
  @Test func aFullTextIndexThatDoesNotFitItsTableIsNoDamage() async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await db.write { tx in
        try tx.execute(
          "CREATE VIRTUAL TABLE \"f\" USING fts5(\"body\", content='n', content_rowid='id')")
        try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
        try tx.execute("DELETE FROM \"n\" WHERE \"id\" = 1")
      }
      let thrown = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          try tx.execute("INSERT INTO \"f\" (\"f\", \"rank\") VALUES ('integrity-check', 1)")
        }
      }
      #expect(try Self.damaged(thrown).extendedCode == 267)
      // a body that catches it and returns is committed
      try await db.write { tx in
        try tx.execute("INSERT INTO \"n\" (\"id\", \"body\") VALUES (1000, 'new')")
        let caught = #expect(throws: SQLiteError.self) {
          try tx.execute("INSERT INTO \"f\" (\"f\", \"rank\") VALUES ('integrity-check', 1)")
        }
        #expect(try Self.damaged(caught).extendedCode == 267)
      }
      let kept: SQL = "SELECT count(*) FROM \"n\" WHERE \"id\" = 1000"
      #expect(try await db.read { tx in try tx.oneValue(kept) as Int64 } == 1)
      #expect(db.damageMet == nil)
      try await db.closeWithEveryFileThere()
    }
  }

  /// No thread of the database is free: each reader and the one writer have a body that waits.
  @Test func itIsToldWhileEveryConnectionIsBusy() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      await #expect(throws: SQLiteError.self) {
        try await db.read { tx in _ = try tx.oneValue(Self.count) as Int64 }
      }
      try await withHolds { holds in
        let write = try await holds.write(of: db)
        let reads = try await holds.reads(db.readerCount, of: db)
        _ = try Self.damaged(db.damageMet)
        try await reads.end()
        try await write.end()
      }
      await db.closeGivingUpLostFiles()
    }
  }
}
