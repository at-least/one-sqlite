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

  private struct ThrownByTheBody: Error {}

  /// The caller is told the damage, and not what the body made of it.
  @Test(arguments: [true, false])
  func whatABodyCaughtItselfIsToldInsideThatBodyAndAfterIt(_ isAWrite: Bool) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let known = Events()
      let body: @Sendable (SQLiteReadTx) throws -> Void = { tx in
        do {
          _ = try tx.oneValue(Self.count) as Int64
        } catch {
          known.add("\(String(describing: db.damageMet))")
          throw ThrownByTheBody()
        }
      }
      let thrown = await #expect(throws: SQLiteError.self) {
        if isAWrite {
          try await db.write { tx in try body(tx) }
        } else {
          try await db.read(body)
        }
      }
      let failure = try Self.damaged(thrown)
      #expect(failure.extendedCode == 11)
      #expect(failure.step == (isAWrite ? .commit : .endRead))
      _ = try Self.damaged(db.damageMet)
      #expect(known.list == ["\(String(describing: db.damageMet))"])
      await db.closeGivingUpLostFiles()
    }
  }

  private struct Past {
    /// What `codeCaught(of:)` gave in the body.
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
      caught.add(Self.codeCaught { _ = try tx.oneValue(Self.count) as Int64 })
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
      rowsKept: try await db.readToRescueRows { tx in try tx.oneValue(kept) })
  }

  @Test(arguments: [true, false])
  func aBodyThatCaughtTheCode11AndReturnedIsRefusedAndNothingOfItIsKept(
    _ isAWrite: Bool
  ) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let past = try await Self.past(aBodyThatCatchesIn: isAWrite, of: db)
      #expect(past.caught == ["11"])
      let failure = try Self.damaged(past.thrown)
      #expect(failure.extendedCode == 11)
      #expect(failure.step == (isAWrite ? .commit : .endRead))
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
      let failure = try Self.damaged(past.thrown)
      #expect(failure.extendedCode == 522)
      #expect(failure.step == (isAWrite ? .commit : .endRead))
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

  /// The database of `statements` with the bytes `old` of its file written over by `new`. Opened anew, so no connection has read a
  /// page.
  private static func database(
    _ folder: URL, _ statements: [SQL], writingOver old: String, by new: String
  ) async throws -> SQLiteDatabase {
    let path = try realPath(folder) + "/test.db"
    let made = try SQLiteDatabase(path: path, file: .mustBeNew)
    try await made.write { tx in for statement in statements { try tx.execute(statement) } }
    try await made.closeWithEveryFileThere()
    try writeOver(old, by: new, in: path)
    return try SQLiteDatabase(path: path, file: .mustExist)
  }

  /// At every place, as SQLite can leave a copy of a row in a part of a page that it uses no more.
  private static func writeOver(_ old: String, by new: String, in path: String) throws {
    try #require(old.utf8.count == new.utf8.count)
    for place in try places(of: old, in: path) {
      try write(Data(new.utf8), at: place, in: path)
    }
  }

  private static func places(of text: String, in path: String) throws -> [Int] {
    let places = try Data(contentsOf: URL(filePath: path)).ranges(of: Data(text.utf8))
    try #require(!places.isEmpty, "no place of the file has \(text)")
    return places.map(\.lowerBound)
  }

  /// Into the file itself, which stays the one that a connection has open.
  private static func write(_ bytes: Data, at place: Int, in path: String) throws {
    let file = try FileHandle(forUpdating: URL(filePath: path))
    defer { try? file.close() }
    try file.seek(toOffset: UInt64(place))
    try file.write(contentsOf: bytes)
  }

  /// What the body caught of `statement`: the code of SQLite's failure, or what came in its place.
  private static func codeCaught(of statement: () throws -> Void) -> String {
    do { try statement() } catch SQLiteError.failed(let failure) {
      return "\(failure.extendedCode)"
    } catch { return "\(error)" }
    return "no error"
  }

  private struct PastTheSchema {
    let caught: [String]
    /// What the body returned, 7, or what the call threw.
    let result: Result<Int, SQLiteError>
    let damageMet: SQLiteError?
  }

  /// A call whose body reads a table, catches the error and returns. Another connection made a table, so SQLite reads the schema again before
  /// the statement runs, and meets there what `damage` did to the entry of a table in the file at the path that it is given.
  private static func past(
    _ folder: URL, aBodyThatCatchesIn isAWrite: Bool, _ damage: (String) throws -> Void
  ) async throws -> PastTheSchema {
    let path = try realPath(folder) + "/test.db"
    let made = try SQLiteDatabase(path: path, file: .mustBeNew)
    try await made.write { tx in
      // on many pages, so that the page of the first is neither the one that the table made later goes to nor beside it: those are read
      // from the log
      for table in 0..<200 {
        try tx.execute(
          "CREATE TABLE \(identifier: "t\(table)") (\"x\" TEXT DEFAULT 'a text by which few of these fit on one page of 4096 bytes') STRICT"
        )
      }
    }
    try await made.closeWithEveryFileThere()
    let db = try SQLiteDatabase(path: path, file: .mustExist)
    let other = try SQLiteDatabase(path: path, file: .mustExist)
    try await other.write { tx in try tx.execute("CREATE TABLE \"new\" (\"x\" INTEGER) STRICT") }
    try damage(path)
    let caught = Events()
    let body: @Sendable (SQLiteReadTx) -> Int = { tx in
      caught.add(codeCaught { _ = try tx.rows("SELECT \"x\" FROM \"t0\"") })
      return 7
    }
    let result: Result<Int, SQLiteError>
    do {
      result = .success(
        isAWrite ? try await db.write { tx in body(tx) } : try await db.read(body))
    } catch let error as SQLiteError { result = .failure(error) }
    await other.closeGivingUpLostFiles()
    await db.closeGivingUpLostFiles()
    return PastTheSchema(caught: caught.list, result: result, damageMet: db.damageMet)
  }

  /// What the call threw, once it is seen that the database remembers the damage of the code 11.
  private static func theDamage(_ past: PastTheSchema) async throws -> RefusalOfACall {
    let remembered = try damaged(past.damageMet).extendedCode
    guard remembered == 11 else {
      throw TestSupportFailure("the database remembers the damage \(remembered), wanted 11")
    }
    return try await refusal { _ = try past.result.get() }
  }

  /// No statement ends by it, and a COMMIT would go through: SQLite read the entry, and could not take its text for a table.
  @Test(arguments: [true, false])
  func aBodyThatCaughtTheCode11OfAMalformedTextInTheSchemaAndReturnedIsRefused(
    _ isAWrite: Bool
  ) async throws {
    try await withScratch { folder in
      let past = try await Self.past(folder, aBodyThatCatchesIn: isAWrite) { path in
        try Self.writeOver("\"t0\" (\"x\" TEXT", by: "\"t0\" (\"x\" ????", in: path)
      }
      #expect(past.caught == ["11"])
      let refused = try await Self.theDamage(past)
      #expect(refused == .byDamage(isAWrite ? .commit : .endRead, code: 11))
    }
  }

  /// The statement by which SQLite reads the schema ends by it.
  @Test(arguments: [true, false])
  func aBodyThatCaughtTheCode11OfADamagedPageOfTheSchemaAndReturnedIsRefused(_ isAWrite: Bool)
    async throws
  {
    try await withScratch { folder in
      let past = try await Self.past(folder, aBodyThatCatchesIn: isAWrite) { path in
        for entry in try Self.places(of: "\"t0\" (\"x\" TEXT", in: path) {
          // the first byte of a page says what kind it is, and there is none of the kind 7
          try Self.write(Data([7]), at: entry - entry % 4096, in: path)
        }
      }
      #expect(past.caught == ["11"])
      let refused = try await Self.theDamage(past)
      #expect(refused == .byDamage(isAWrite ? .commit : .endRead, code: 11))
    }
  }

  /// Writes a row and runs `statement` in one body, which catches the error of the code `code` and returns. Gives what the write threw, once
  /// it is seen that the row was not kept.
  private static func writeAndCatch(
    _ code: String, of statement: SQL, in db: SQLiteDatabase
  ) async throws -> RefusalOfACall {
    let caught = Events()
    let refused = try await refusal {
      try await db.write { tx in
        try tx.execute("INSERT INTO \"other\" (\"x\") VALUES (42)")
        caught.add(Self.codeCaught { try tx.execute(statement) })
      }
    }
    let kept = try await db.readToRescueRowsByTheWriter { tx in
      try tx.oneValue("SELECT count(*) FROM \"other\" WHERE \"x\" = 42") as Int64
    }
    guard caught.list == [code] else {
      throw TestSupportFailure(
        "the body caught \(caught.list), wanted [\(code)]: look at which bytes of the file were written over"
      )
    }
    guard kept == 0 else {
      throw TestSupportFailure("the write's row was kept, and the write gave \(refused)")
    }
    return refused
  }

  /// The code 779, of a row that an index does not have, met as the row is deleted. SQLite itself would commit it.
  @Test func aWriteWhoseBodyCaughtTheCode779AndReturnedIsRefusedAndNotKept() async throws {
    try await withScratch { folder in
      let db = try await Self.database(
        folder,
        [
          "CREATE TABLE \"t\" (\"id\" INTEGER PRIMARY KEY, \"key\" TEXT) STRICT",
          "CREATE INDEX \"byKey\" ON \"t\" (\"key\")",
          "CREATE TABLE \"other\" (\"x\" INTEGER) STRICT",
          "INSERT INTO \"t\" (\"id\", \"key\") VALUES (2, 'the key of the row')",
        ],
        // the index alone has the row's number, 2, behind the key
        writingOver: "the key of the row\u{2}", by: "the key of no row!\u{2}")
      #expect(
        try await Self.writeAndCatch(
          "779", of: "DELETE FROM \"t\" WHERE \"id\" = 2", in: db)
          == .byDamage(.commit, code: 779))
      #expect(try Self.damaged(db.damageMet).extendedCode == 779)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The code 523, of a `sqlite_sequence` that has not the two columns of SQLite's own. SQLite itself would commit it.
  @Test func aWriteWhoseBodyCaughtTheCode523AndReturnedIsRefusedAndNotKept() async throws {
    try await withScratch { folder in
      let db = try await Self.database(
        folder,
        [
          "CREATE TABLE \"t\" (\"id\" INTEGER PRIMARY KEY AUTOINCREMENT, \"x\" TEXT) STRICT",
          "CREATE TABLE \"other\" (\"x\" INTEGER) STRICT",
          "INSERT INTO \"t\" (\"x\") VALUES ('first')",
        ],
        writingOver: "CREATE TABLE sqlite_sequence(name,seq)",
        by: "CREATE TABLE sqlite_sequence(a,b,c   )")
      #expect(
        try await Self.writeAndCatch(
          "523", of: "INSERT INTO \"t\" (\"x\") VALUES ('second')", in: db)
          == .byDamage(.commit, code: 523))
      #expect(try Self.damaged(db.damageMet).extendedCode == 523)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The code 267 of a column that the index takes from its table, where the row is gone.
  @Test func aReadWhoseBodyCaughtTheCode267AndReturnedGivesItsValueAndIsNoDamage() async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await db.write { tx in
        try tx.execute(
          "CREATE VIRTUAL TABLE \"f\" USING fts5(\"body\", content='n', content_rowid='id')")
        try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
        try tx.execute("DELETE FROM \"n\" WHERE \"body\" = 'last'")
      }
      let caught = Events()
      let returned = try await db.read { tx in
        caught.add(
          Self.codeCaught {
            _ = try tx.rows("SELECT \"body\" FROM \"f\" WHERE \"f\" MATCH 'last'")
          })
        return 7
      }
      #expect(caught.list == ["267"])
      #expect(returned == 7)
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
        let write = try await holds.theWriter(of: db)
        let reads = try await holds.reads(db.readerCount, of: db)
        _ = try Self.damaged(db.damageMet)
        try await reads.end()
        try await write.end()
      }
      await db.closeGivingUpLostFiles()
    }
  }
}
