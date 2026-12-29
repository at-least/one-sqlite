import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// `letSQLiteFindDamage(extendedCode:in:)`: what a program sees of a database that has met damage, and that its files stay whole.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct DamageFoundBySQLiteTests {
  private static let codes: [Int32] = [11, 522]
  private static let words: SQL = "SELECT sum(length(\"body\")) FROM \"n\""
  private static let ids: SQL = "SELECT \"id\" FROM \"n\" ORDER BY \"id\""

  /// 300 rows on many pages in the file, and one more in the log alone. Each connection has read them all, and has them in memory.
  private static func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let path = try realPath(folder) + "/test.db"
    let db = try SQLiteDatabase(path: path, file: .mustBeNew)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      for _ in 0..<300 {
        try tx.execute(
          "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
      }
    }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in
      try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('last')")
      _ = try tx.oneValue(words) as Int64
    }
    _ = try await onEveryReader(of: db) { tx, _ in try tx.oneValue(words) as Int64 }
    return (db, path)
  }

  /// What the files have for a program that opens them, once no connection of the test's is open.
  private static func idsAtThePath(_ path: String) async throws -> [Int64] {
    let anew = try SQLiteDatabase(path: path, file: .mustExist)
    let (ids, faults) = try await anew.read { tx in
      (try tx.values(ids) as [Int64], try tx.values("PRAGMA integrity_check") as [String])
    }
    try await anew.closeWithEveryFileThere()
    guard faults == ["ok"] else {
      throw TestSupportFailure(
        "PRAGMA integrity_check of `\(path)`, opened anew, gave \(faults), wanted [\"ok\"]: look at which false page MeetingDamage.swift let SQLite write into a file"
      )
    }
    return ids
  }

  private static func code(_ error: (any Error)?) -> Int32? {
    guard case .failed(let failure)? = error as? SQLiteError else { return nil }
    return failure.extendedCode
  }

  private static func step(_ error: (any Error)?) -> SQLiteStep? {
    guard case .failed(let failure)? = error as? SQLiteError else { return nil }
    return failure.step
  }

  /// What a database answers that has met damage, each with the code and the step of its error, and what is open once it was closed.
  private static func afterwards(_ db: SQLiteDatabase, at path: String) async throws -> [String] {
    var answers = ["damageMet \(told(db.damageMet))"]
    do {
      try await db.emptyWriteAheadLog()
      answers.append("emptied")
    } catch { answers.append(told(error)) }
    do {
      try await db.vacuum()
      answers.append("rebuilt")
    } catch { answers.append(told(error)) }
    answers.append(told(await db.close()))
    await db.closeGivingUpLostFiles()
    answers.append("\(try openPaths().count { $0.hasPrefix(path) }) files open")
    return answers
  }

  private static func damaged(_ code: Int32) -> [String] {
    [
      "damageMet \(code) damageMet", "\(code) emptyWriteAheadLog", "\(code) vacuum",
      "stays open \(code) close", "0 files open",
    ]
  }

  private static func told(_ error: (any Error)?) -> String {
    guard case .failed(let failure)? = error as? SQLiteError else {
      return error.map { "\($0)" } ?? "none"
    }
    return "\(failure.extendedCode) \(failure.step)"
  }

  private static func told(_ answer: SQLiteClose) -> String {
    guard case .stillOpenAsAFileIsDamaged(let error) = answer else { return "\(answer)" }
    return "stays open \(told(error))"
  }

  // The five uses

  @Test(arguments: codes) func aReadMeetsTheDamage(_ wanted: Int32) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: wanted, in: db)
      #expect(db.damageMet == nil, "no call has read a page")
      let thrown = await #expect(throws: SQLiteError.self) {
        _ = try await db.read { tx in try tx.oneValue(Self.words) as Int64 }
      }
      #expect(Self.code(thrown) == wanted)
      #expect(Self.step(thrown) == .statement)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  @Test(arguments: codes) func aWriteMeetsTheDamageAndNothingOfItIsKept(_ wanted: Int32)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: wanted, in: db)
      let thrown = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          try tx.execute("CREATE TABLE \"new\" (\"x\" INTEGER) STRICT")
          try tx.execute("DELETE FROM \"n\" WHERE \"id\" = 7")
        }
      }
      #expect(Self.code(thrown) == wanted)
      #expect(Self.step(thrown) == .statement)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  /// The call was made before the close, which waits for it, and reads only then.
  @Test(arguments: codes) func aCallThatReadsWhileTheProgramIsClosingMeetsTheDamage(
    _ wanted: Int32
  ) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: wanted, in: db)
        let reading = holds.latch()
        let read = holds.task {
          try await db.read { tx in
            try reading.hold()
            _ = try tx.oneValue(Self.words) as Int64
          }
        }
        try await reading.waitEntered()
        let closing = holds.task { await db.close() }
        try await untilCloseBegan(refusing: { try await db.read { _ in } })
        reading.release()
        let thrown = await #expect(throws: SQLiteError.self) { try await read.value }
        #expect(Self.code(thrown) == wanted)
        #expect(Self.told(try await closing.value) == "stays open \(wanted) close")
        #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
        #expect(try await Self.idsAtThePath(path) == Array(1...301))
      }
    }
  }

  /// With 11 SQLite leaves the transaction to its end, which refuses it; with 522 it ends a write by itself.
  @Test(arguments: codes, [true, false]) func aBodyThatCatchesTheErrorAndReturnsIsRefused(
    _ wanted: Int32, _ isAWrite: Bool
  ) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: wanted, in: db)
      let seen = Events()
      let body: @Sendable (SQLiteReadTx) -> Void = { tx in
        do {
          _ = try tx.oneValue(Self.words) as Int64
          seen.add("no error")
        } catch { seen.add("\(Self.code(error) ?? 0) \(Self.code(db.damageMet) ?? 0)") }
      }
      let thrown = await #expect(throws: SQLiteError.self) {
        if isAWrite {
          try await db.write { tx in
            try tx.execute("CREATE TABLE \"new\" (\"x\" INTEGER) STRICT")
            body(tx)
          }
        } else {
          try await db.read(body)
        }
      }
      #expect(seen.list == ["\(wanted) \(wanted)"])
      if wanted == 522, isAWrite {
        #expect(thrown == .rolledBack(sql: nil))
      } else {
        #expect(Self.step(thrown) == .commit)
        #expect(Self.code(thrown) == (wanted == 11 ? 11 : 1))
      }
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
      let anew = try SQLiteDatabase(path: path, file: .mustExist)
      let tables: [String] = try await anew.read { tx in
        try tx.values("SELECT \"name\" FROM \"sqlite_schema\"")
      }
      #expect(tables == ["n"])
      try await anew.closeWithEveryFileThere()
    }
  }

  /// Its body runs already as the caller is cancelled, so the caller waits for its end and is told the error of its statement.
  @Test(arguments: codes) func aCallWhoseCallerIsCancelledMeetsTheDamage(_ wanted: Int32)
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: wanted, in: db)
        let reading = holds.latch()
        let read = holds.task {
          try await db.read { tx in
            try reading.hold()
            _ = try tx.oneValue(Self.words) as Int64
          }
        }
        try await reading.waitEntered()
        read.cancel()
        #expect(db.damageMet == nil)
        reading.release()
        let thrown = await #expect(throws: SQLiteError.self) { try await read.value }
        #expect(Self.code(thrown) == wanted)
        #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
        #expect(try await Self.idsAtThePath(path) == Array(1...301))
      }
    }
  }

  // Whichever statement comes first

  private static let statements: [SQL] = [
    "SELECT count(*) FROM \"small\"",
    "SELECT \"word\" FROM \"small\" WHERE \"word\" = 'one'",
    "SELECT \"x\" FROM \"keyed\" WHERE \"key\" = 'k'",
    "SELECT count(*) FROM \"empty\"",
    "SELECT rowid FROM \"f\" WHERE \"f\" MATCH 'one'",
    "INSERT INTO \"empty\" (\"x\") VALUES (1)",
    "UPDATE \"small\" SET \"word\" = 'two'",
    "INSERT INTO \"f\" (\"body\") VALUES ('two')",
    "CREATE INDEX \"another\" ON \"small\" (\"word\")",
  ]

  @Test(arguments: codes, statements.indices) func theFirstStatementThatReadsAPageMeetsIt(
    _ wanted: Int32, _ which: Int
  ) async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      let db = try SQLiteDatabase(path: path, file: .mustBeNew)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"small\" (\"word\" TEXT UNIQUE) STRICT")
        try tx.execute("INSERT INTO \"small\" (\"word\") VALUES ('one')")
        try tx.execute(
          "CREATE TABLE \"keyed\" (\"key\" TEXT PRIMARY KEY, \"x\" INTEGER) STRICT, WITHOUT ROWID")
        try tx.execute("INSERT INTO \"keyed\" (\"key\", \"x\") VALUES ('k', 1)")
        try tx.execute("CREATE TABLE \"empty\" (\"x\" INTEGER) STRICT")
        try tx.execute("CREATE VIRTUAL TABLE \"f\" USING fts5(\"body\")")
        try tx.execute("INSERT INTO \"f\" (\"body\") VALUES ('one')")
      }
      try await letSQLiteFindDamage(extendedCode: wanted, in: db)
      let thrown = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          if which < 5 {
            _ = try tx.rows(Self.statements[which])
          } else {
            try tx.execute(Self.statements[which])
          }
        }
      }
      #expect(Self.code(thrown) == wanted)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      let anew = try SQLiteDatabase(path: path, file: .mustExist)
      let left: [String] = try await anew.read { tx in
        try tx.values("SELECT \"word\" FROM \"small\" UNION ALL SELECT \"body\" FROM \"f\"")
      }
      #expect(left == ["one", "one"])
      try await anew.closeWithEveryFileThere()
    }
  }

  @Test(arguments: codes) func eachReaderMeetsIt(_ wanted: Int32) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: wanted, in: db)
        let latches = (0..<db.readerCount).map { _ in holds.latch() }
        let reads = latches.map { latch in
          holds.task {
            try await db.read { tx in
              try latch.hold()
              _ = try tx.oneValue(Self.words) as Int64
            }
          }
        }
        // each has a reader of its own once all are held
        for latch in latches { try await latch.waitEntered() }
        for latch in latches { latch.release() }
        for read in reads {
          let thrown = await #expect(throws: SQLiteError.self) { try await read.value }
          #expect(Self.code(thrown) == wanted)
        }
        #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      }
    }
  }

  // The log, once damage was met

  private static func atThePath(_ path: String) -> [Data?] {
    ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
  }

  /// A commit of more than the 1,000 pages after which SQLite copies the log by itself, in a table made after the damage was met.
  @Test(arguments: codes) func onceItWasMetTheLogIsNotCopiedByACommit(_ wanted: Int32) async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: wanted, in: db)
      _ = try? await db.read { tx in try tx.oneValue(Self.words) as Int64 }
      let before = Self.atThePath(path)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"new\" (\"x\" INTEGER PRIMARY KEY, \"body\" BLOB) STRICT")
        for _ in 0..<1_100 {
          try tx.execute("INSERT INTO \"new\" (\"body\") VALUES (zeroblob(4000))")
        }
      }
      let after = Self.atThePath(path)
      #expect(after[0] == before[0], "nothing was copied into the file")
      #expect(after[1]?.count ?? 0 > 1_100 * 4096)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(wanted))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  // While no call has met it, the package and SQLite work with the files, and must not carry the damage into them

  @Test func aCopyOfTheLogTakesNoMalformedPageIntoTheFile() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 11, in: db)
      try await db.emptyWriteAheadLog()
      #expect(Self.atThePath(path)[1] == Data())
      #expect(db.damageMet == nil)
      // the pages come from the file now
      let thrown = await #expect(throws: SQLiteError.self) {
        _ = try await db.read { tx in try tx.oneValue(Self.words) as Int64 }
      }
      #expect(Self.code(thrown) == 11)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(11))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  @Test(arguments: codes) func aCloseBeforeAnyCallMetItLeavesTheFilesWhole(_ code: Int32)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: code, in: db)
      #expect(await db.close() == .closed)
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  @Test func theEmptyingItselfMeetsALogThatWasCut() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 522, in: db)
      let thrown = await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
      #expect(Self.code(thrown) == 522)
      #expect(try await Self.afterwards(db, at: path) == Self.damaged(522))
      #expect(try await Self.idsAtThePath(path) == Array(1...301))
    }
  }

  @Test(arguments: codes) func anotherDatabaseAtThePathMeetsNothing(_ code: Int32) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: code, in: db)
      let other = try SQLiteDatabase(path: path, file: .mustExist)
      let ids: [Int64] = try await other.read { tx in try tx.values(Self.ids) }
      #expect(ids == Array(1...301))
      #expect(other.damageMet == nil)
      #expect(db.damageMet == nil)
      try await other.closeWithEveryFileThere()
      await db.closeGivingUpLostFiles()
    }
  }

  // The ways to get it wrong

  /// Nil where it was not refused.
  private static func refusal(_ code: Int32, _ db: SQLiteDatabase) async throws -> String? {
    do {
      try await letSQLiteFindDamage(extendedCode: code, in: db)
      return nil
    } catch let error as SQLiteTestingError { return error.description }
  }

  @Test(arguments: [
    (Int32(779), "delete the row of that key"), (267, "VALUES('integrity-check', 1)"),
    (26, "call errorOfACall("), (10, "call errorOfACall("), (0, "call errorOfACall("),
  ]) func anotherCodeIsRefusedWithTheWayToGetIt(_ code: Int32, _ way: String) async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      let words = try #require(try await Self.refusal(code, db))
      #expect(words.contains("was asked for the code \(code), and has SQLite find 11"), "\(words)")
      #expect(words.contains(way), "\(words)")
      let sum: Int64 = try await db.read { tx in try tx.oneValue(Self.words) }
      #expect(sum == 270_004)
      try await db.closeWithEveryFileThere()
    }
  }

  @Test(arguments: codes, codes) func aSecondCallForADatabaseIsRefused(
    _ first: Int32, _ second: Int32
  ) async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: first, in: db)
      let words = try #require(try await Self.refusal(second, db))
      #expect(words.contains("give each test a database of its own"), "\(words)")
      _ = try? await db.read { tx in try tx.oneValue(Self.words) as Int64 }
      #expect(Self.code(db.damageMet) == first)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aDatabaseThatMetRealDamageIsRefused() async throws {
    try await withScratch { folder in
      let (made, path) = try await Self.database(folder)
      try await made.closeWithEveryFileThere()
      let db = try SQLiteDatabase(path: path, file: .mustExist)
      var found = stat()
      try #require(unsafe stat(path, &found) == 0)
      try #require(unsafe truncate(path, found.st_size - 10 * 4096) == 0)
      _ = try? await db.read { tx in try tx.oneValue(Self.words) as Int64 }
      let words = try #require(try await Self.refusal(522, db))
      #expect(words.contains("met a damaged file before, by the code 11"), "\(words)")
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aClosedDatabaseThrowsWhatEveryCallThrows() async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await db.closeWithEveryFileThere()
      await #expect(throws: SQLiteError.closed) {
        try await letSQLiteFindDamage(extendedCode: 11, in: db)
      }
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// Its second page says where the others belong. With 522 that page is gone as each other is.
    @Test func aDatabaseWithAutoVacuumIsRefusedFor11AndMeets522() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let ended = try await onAThreadOfItsOwn {
          try Child(
            try productsFolder().appending(path: "sqlite3").path,
            arguments: [
              path, "PRAGMA auto_vacuum = FULL",
              "CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT",
              "INSERT INTO \"n\" (\"body\") VALUES ('one'), ('two')",
            ], joiningErrors: true
          ).toItsEnd(within: patience, awaiting: "the end of sqlite3")
        }
        #expect(ended.status == 0, "sqlite3 printed \(ended.printed)")
        let db = try SQLiteDatabase(path: path, file: .mustExist)
        let words = try #require(try await Self.refusal(11, db))
        #expect(words.contains("without PRAGMA auto_vacuum"), "\(words)")
        #expect(try await db.read { tx in try tx.values(Self.ids) as [Int64] } == [1, 2])
        try await letSQLiteFindDamage(extendedCode: 522, in: db)
        let thrown = await #expect(throws: SQLiteError.self) {
          try await db.write { tx in try tx.execute("DELETE FROM \"n\"") }
        }
        #expect(Self.code(thrown) == 522)
        #expect(try await Self.afterwards(db, at: path) == Self.damaged(522))
        #expect(try await Self.idsAtThePath(path) == [1, 2])
      }
    }
  #endif
}
