import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// `read`, `write` and `writeWithoutForeignKeys` once a file of the database was lost or a call met damage: none gives an answer or keeps a
/// change.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct RefusedByItsFilesTests {
  private struct ThrownByTheBody: Error {}

  /// A database of the row 1, which waits for a lock for longer than a test does.
  private static func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let db = try await freshDatabase(folder, busyTimeout: longerThanPatience)
    try await insertIntoT(1, in: db)
    return (db, try realPath(folder) + "/test.db")
  }

  private static func write2(_ tx: SQLiteReadTx) throws {
    guard let tx = tx as? SQLiteWriteTx else { return }
    try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)")
  }

  private static func rows(_ tx: SQLiteReadTx) throws -> [Int64] {
    try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
  }

  /// Each call that did not throw what `wanted` says of it, or whose body ran: none where each was refused so. No call here looks for a loss.
  private static func notRefused(
    by db: SQLiteDatabase, _ wanted: (OrdinaryCall) -> RefusalOfACall
  ) async throws -> [String] {
    var wrong: [String] = []
    for call in OrdinaryCall.allCases {
      let (refused, bodyRan) = try await call.refusal(by: db)
      if refused != wanted(call) || bodyRan {
        wrong.append(
          "\(call.rawValue): \(refused), wanted \(wanted(call)); \(bodyRan ? "its body ran" : "no body ran")"
        )
      }
    }
    return wrong
  }

  // A loss

  @Test(arguments: OrdinaryCall.allCases, FateOfTheFiles.allCases)
  func theCallInWhoseBodyAFileIsLostGivesNothingAndEachOneAfterItIsNotBegun(
    _ call: OrdinaryCall, _ fate: FateOfTheFiles
  ) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      // by names that stay whatever befalls the ones that the database has
      for end in ["", "-wal"] {
        try FileManager.default.linkItem(atPath: path + end, toPath: path + end + ".kept")
      }
      func kept() -> [Data?] {
        ["", "-wal"].map { FileManager.default.contents(atPath: path + $0 + ".kept") }
      }
      let there = kept()
      let refused = try await refusal {
        try await call(db) { tx in
          try Self.write2(tx)
          _ = try fate.befall(path)
        }
      }
      #expect(refused == .byALoss(call.end))
      #expect(db.lossMet?.looks.count == 1)
      #expect(try await Self.notRefused(by: db) { .byALoss($0.begin) } == [], "after the loss")
      let after = kept()
      #expect(after[1] == there[1], "nothing of the write is in the log")
      #expect([there[0], Data()].contains(after[0]), "nor in the file, which one fate empties")
      #expect(try await db.readToRescueRowsByTheWriter(Self.rows) == [1])
      await db.closeGivingUpLostFiles()
    }
  }

  @Test(arguments: ["", "-wal", "-shm"])
  func theCallsStayRefusedOnceTheLostFileIsBack(_ end: String) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try FileManager.default.moveItem(atPath: path + end, toPath: path + ".away")
      try #require(try await db.lostFiles().count == 1)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path + end)
      try #require(try await db.lostFiles() == [])
      #expect(try await Self.notRefused(by: db) { .byALoss($0.begin) } == [], "with the file back")
      let met = try #require(db.lossMet)
      #expect(try await db.forgetLossMetOnAPersonsWord(met) == .forgotten)
      try await insertIntoT(2, in: db)
      #expect(try await db.read(Self.rows) == [1, 2], "a person's word ends it")
      try await db.closeWithEveryFileThere()
    }
  }

  @Test(arguments: OrdinaryCall.allCases)
  func aFolderThatMayNotBeSearchedIsALossToo(_ call: OrdinaryCall) async throws {
    guard permissionsBind(orSayNotHeld: "a call in a folder that may not be searched") else {
      return
    }
    try await withScratch { folder in
      let home = folder.appending(path: "home")
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
      let (db, _) = try await Self.database(home)
      // withScratch cannot delete it shut
      defer { #expect(unsafe chmod(home.path, 0o700) == 0) }
      let refused = try await refusal {
        try await call(db) { tx in
          try Self.write2(tx)
          try #require(unsafe chmod(home.path, 0) == 0)
        }
      }
      #expect(refused == .byALoss(call.end))
      #expect(try await call.refusal(by: db) == (.byALoss(call.begin), false))
      await db.closeGivingUpLostFiles()
    }
  }

  /// As a body does that finds no row in a file that was lost, and takes the lack for a fact.
  @Test(arguments: OrdinaryCall.allCases)
  func theLossIsThrownInPlaceOfAnErrorOfTheBodysOwn(_ call: OrdinaryCall) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let refused = try await refusal {
        try await call(db) { tx in
          try Self.write2(tx)
          try FileManager.default.removeItem(atPath: path)
          throw ThrownByTheBody()
        }
      }
      #expect(refused == .byALoss(call.end))
      #expect(try await db.readToRescueRowsByTheWriter(Self.rows) == [1])
      await db.closeGivingUpLostFiles()
    }
  }

  /// Its files are sound, and that damage says nothing of them.
  @Test func theErrorOfAnotherDatabasesDamageGivesWayToALossAndIsThrownWhereNothingIsLost()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let ofAnother = try errorOfACall(
        .statement("SELECT 1"), extendedCode: 11, onDatabaseAt: path + ".another")
      await #expect(throws: ofAnother) { try await db.read { _ in throw ofAnother } }
      #expect(db.damageMet == nil)
      let refused = try await refusal {
        try await db.read { _ in
          try FileManager.default.removeItem(atPath: path)
          throw ofAnother
        }
      }
      #expect(refused == .byALoss(.endRead))
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aClosedDatabaseThatLostAFileSaysThatItIsClosed() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try FileManager.default.removeItem(atPath: path)
      try #require(try await refusal { try await insertIntoT(2, in: db) } == .byALoss(.commit))
      await db.closeGivingUpLostFiles()
      for call in OrdinaryCall.allCases {
        await #expect(throws: SQLiteError.closed, "\(call.rawValue)") {
          try await call(db) { _ in }
        }
      }
    }
  }

  @Test func aDatabaseWithALossThatACloseHoldsSaysThatItIsClosed() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let held = try await holds.theWriter(of: db)
        try await Self.findTheLoss(of: path, by: db)
        let close = holds.task { await db.close() }
        try await untilCloseBegan(refusing: { try await db.readToRescueRows { _ in } })
        for call in OrdinaryCall.allCases {
          await #expect(throws: SQLiteError.closed, "\(call.rawValue)") {
            try await call(db) { _ in }
          }
        }
        try await held.end()
        _ = try await close.value
        await db.closeGivingUpLostFiles()
      }
    }
  }

  // Where no body ran, nobody looks

  @Test func aReadWhoseLimitPassedBeforeItsBodyLooksForNothing() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try FileManager.default.removeItem(atPath: path)
      await #expect(throws: SQLiteError.timedOut(sql: nil, limit: .zero)) {
        try await db.read(within: .zero) { _ in }
      }
      #expect(db.lossMet == nil)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aWriteThatCouldNotBeginLooksForNothing() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder, busyTimeout: .zero)
        let path = try realPath(folder) + "/test.db"
        let other = try SQLiteDatabase(path: path, file: .mustExist)
        let held = try await holds.write(of: other)
        try FileManager.default.removeItem(atPath: path)
        let thrown = await #expect(throws: SQLiteError.self) { try await db.write { _ in } }
        guard case .busy? = thrown else {
          Issue.record("the write threw \(String(describing: thrown)), wanted a .busy")
          return
        }
        #expect(db.lossMet == nil)
        #expect(try await refusal { try await held.end() } == .byALoss(.commit))
        await other.closeGivingUpLostFiles()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  // The calls that wait

  /// A look by a read, which notes what it finds for each connection.
  private static func findTheLoss(of path: String, by db: SQLiteDatabase) async throws {
    try FileManager.default.removeItem(atPath: path)
    try #require(try await refusal { try await db.read { _ in } } == .byALoss(.endRead))
  }

  /// Were one to wait for its turn first, the test would come to its own limit.
  @Test func aCallOfADatabaseWhoseLossIsKnownIsRefusedWhileEachConnectionIsHeld() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let writer = try await holds.theWriter(of: db)
        try await withReadersHeld(db.readerCount - 1, of: db) {
          try await Self.findTheLoss(of: path, by: db)
          let latch = holds.latch()
          let last = holds.task { try await db.readToRescueRows { _ in try latch.hold() } }
          try await latch.waitEntered()
          #expect(try await Self.notRefused(by: db) { .byALoss($0.begin) } == [], "with none free")
          latch.release()
          try await last.value
        }
        try await writer.end()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// The one that waits for the lock, and each behind it: were one to wait its `busyTimeout`, the test would come to its own limit.
  @Test func aWriteThatWaitsForAnotherProgramsLockAndTheOneBehindItEndOnceALossIsFound()
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let other = try SQLiteDatabase(path: path, file: .mustExist)
        let held = try await holds.write(of: other)
        let bodies = Counter()
        let waiting = holds.keep(
          try await callWaitingForALock { try await db.write { _ in bodies.add() } })
        let order = CallOrder()
        let behind = holds.task(executorPreference: order) {
          try await db.write { _ in bodies.add() }
        }
        await order.allCalled()
        try await Self.findTheLoss(of: path, by: db)
        // `other` has the lock still
        let (ofTheOne, ofTheNext) = (
          try await refusal { try await waiting.value },
          try await refusal { try await behind.value }
        )
        #expect(ofTheOne == .byALoss(.beginWrite))
        #expect(ofTheNext == .byALoss(.beginWrite))
        #expect(bodies.now == 0)
        // whose own look finds the loss too
        #expect(try await refusal { try await held.end() } == .byALoss(.commit))
        await other.closeGivingUpLostFiles()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  @Test func aWriteThatWaitsForAnotherProgramsLockEndsOnceDamageIsMet() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: 11, in: db)
        let other = try SQLiteDatabase(path: path, file: .mustExist)
        let held = try await holds.write(of: other)
        let waiting = holds.keep(try await callWaitingForALock { try await db.write { _ in } })
        let met = try await refusal { try await db.read { tx in _ = try Self.rows(tx) } }
        #expect(met == .byDamage(.statement, code: 11))
        #expect(
          try await refusal { try await waiting.value } == .byDamage(.beginWrite, code: 11))
        try await held.end()
        await other.closeGivingUpLostFiles()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  // Damage

  @Test(arguments: [Int32(11), 522])
  func afterDamageEachCallIsNotBegunAndAPersonsWordForALossChangesNothing(_ code: Int32)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: code, in: db)
      let met = try await refusal { try await db.read { tx in _ = try Self.rows(tx) } }
      try #require(met == .byDamage(.statement, code: code))
      #expect(
        try await Self.notRefused(by: db) { .byDamage($0.begin, code: code) } == [], "after damage")
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      try #require(try await db.lostFiles().count == 1)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
      #expect(
        try await Self.notRefused(by: db) { .byDamage($0.begin, code: code) } == [], "after both")
      let loss = try #require(db.lossMet)
      #expect(try await db.forgetLossMetOnAPersonsWord(loss) == .forgotten)
      #expect(
        try await Self.notRefused(by: db) { .byDamage($0.begin, code: code) } == [],
        "after the word")
      await db.closeGivingUpLostFiles()
    }
  }

  /// A statement in the held body would meet the damage itself.
  @Test(arguments: OrdinaryCall.allCases)
  func damageThatAnotherCallMetWhileABodyRanRefusesIt(_ call: OrdinaryCall) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, _) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: 11, in: db)
        let latch = holds.latch()
        let held = holds.task { try await call(db) { _ in try latch.hold() } }
        try await latch.waitEntered()
        let met = try await refusal { try await db.read { tx in _ = try Self.rows(tx) } }
        #expect(met == .byDamage(.statement, code: 11))
        latch.release()
        #expect(try await refusal { try await held.value } == .byDamage(call.end, code: 11))
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// The body has caught the error of the damage, and then a file goes, or the system does not answer the look.
  @Test(arguments: OrdinaryCall.allCases)
  func damageComesBeforeALossAndBeforeALookThatIsNotAnswered(_ call: OrdinaryCall) async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 11, in: db)
      let refused = try await refusal {
        try await call(db) { tx in
          _ = try? Self.rows(tx)
          try FileManager.default.removeItem(atPath: path)
        }
      }
      #expect(refused == .byDamage(call.end, code: 11))
      #expect(db.lossMet?.looks.count == 1, "the look is made and noted all the same")
      await db.closeGivingUpLostFiles()
    }
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 11, in: db)
      try await refusingTheLookForLostFiles(on: db) {
        let refused = try await refusal { try await call(db) { tx in _ = try? Self.rows(tx) } }
        #expect(refused == .byDamage(call.end, code: 11))
      }
      await db.closeGivingUpLostFiles()
    }
  }

  /// As a program's own wrapper does that asks after the damage in the body: that error names no statement of the call.
  @Test(arguments: OrdinaryCall.allCases)
  func theDamageMetThatABodyThrowsIsToldWithTheStepOfItsCall(_ call: OrdinaryCall) async throws {
    try await withScratch { folder in
      let (db, _) = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 11, in: db)
      let refused = try await refusal {
        try await call(db) { tx in
          _ = try? Self.rows(tx)
          throw try #require(db.damageMet)
        }
      }
      #expect(refused == .byDamage(call.end, code: 11))
      await db.closeGivingUpLostFiles()
    }
  }

  /// The error of the statement names it, and that of a body which caught it is the damage as another call met it.
  @Test(arguments: OrdinaryCall.allCases, [Int32(11), 522])
  func aBodyThatMetDamageGivesNothingWhetherItCaughtTheErrorOrNot(
    _ call: OrdinaryCall, _ code: Int32
  ) async throws {
    for catches in [true, false] {
      try await withScratch { folder in
        let (db, _) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: code, in: db)
        let refused = try await refusal {
          try await call(db) { tx in
            do { _ = try Self.rows(tx) } catch { if !catches { throw error } }
          }
        }
        #expect(refused == .byDamage(catches ? call.end : .statement, code: code))
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// SQLite copies the log at the commit that brings it to 1000 pages, and finds the file too short for that. The write is committed by then.
  @Test func aWriteAtWhoseCommitTheCopyOfTheLogMeetsDamageReturnsAndTheNextCallIsRefused()
    async throws
  {
    try await withScratch { folder in
      let (made, path) = try await Self.database(folder)
      try await made.write { tx in
        try tx.execute("CREATE TABLE \"big\" (\"body\" BLOB) STRICT")
        try tx.execute("INSERT INTO \"big\" (\"body\") VALUES (zeroblob(20000000))")
        try tx.execute("CREATE TABLE \"new\" (\"body\" BLOB) STRICT")
      }
      try await made.closeWithEveryFileThere()
      let db = try SQLiteDatabase(path: path, file: .mustExist)
      try await db.write { tx in
        try Self.write2(tx)
        try tx.execute("INSERT INTO \"new\" (\"body\") VALUES (randomblob(4200000))")
        // one page stays: a file without a byte is a lost one
        try #require(unsafe truncate(path, 4096) == 0)
      }
      #expect(db.lossMet == nil)
      let met = try #require(db.damageMet)
      guard case .failed(let failure) = met else {
        Issue.record("db.damageMet has \(met), wanted a .failed")
        return
      }
      #expect(
        try await Self.notRefused(by: db) { .byDamage($0.begin, code: failure.extendedCode) } == [],
        "after the commit")
      #expect(try await db.readToRescueRowsByTheWriter(Self.rows) == [1, 2])
      await db.closeGivingUpLostFiles()
    }
  }

  /// The check of the keys reads the file, and one that was emptied has none of its pages: what it would say is no answer to the loss.
  @Test func aLossInTheBodyOfAWriteWithoutForeignKeysIsToldBeforeTheKeysAreChecked() async throws {
    try await withScratch { folder in
      let (made, path) = try await Self.database(folder)
      try await made.write { tx in
        try tx.execute("CREATE TABLE \"p\" (\"id\" INTEGER PRIMARY KEY) STRICT")
        try tx.execute(
          "CREATE TABLE \"c\" (\"p\" INTEGER NOT NULL REFERENCES \"p\" (\"id\")) STRICT")
        try tx.execute("INSERT INTO \"p\" (\"id\") VALUES (1)")
        try tx.execute("INSERT INTO \"c\" (\"p\") VALUES (1)")
      }
      try await made.closeWithEveryFileThere()
      let db = try SQLiteDatabase(path: path, file: .mustExist)
      let refused = try await refusal {
        try await db.writeWithoutForeignKeys { tx in
          try Self.write2(tx)
          try #require(unsafe truncate(path, 0) == 0)
        }
      }
      #expect(refused == .byALoss(.commit))
      #expect(db.damageMet == nil)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The check would read each row of the tables with keys, and so take the place of those that the memory of the connection alone has.
  @Test func aWriteWithoutForeignKeysThatIsRefusedByALossLeavesTheRowsOfItsConnectionsMemory()
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let (made, path) = try await Self.database(folder)
        try await made.write { tx in
          try tx.execute(
            "CREATE TABLE \"p\" (\"id\" INTEGER PRIMARY KEY, \"body\" BLOB NOT NULL) STRICT")
          try tx.execute(
            "CREATE TABLE \"c\" (\"p\" INTEGER NOT NULL REFERENCES \"p\" (\"id\"), \"body\" BLOB NOT NULL) STRICT"
          )
          // more pages than the memory of a connection holds
          for id in 1...400 {
            try tx.execute("INSERT INTO \"p\" (\"id\", \"body\") VALUES (\(id), randomblob(4000))")
            try tx.execute("INSERT INTO \"c\" (\"p\", \"body\") VALUES (\(id), randomblob(4000))")
          }
        }
        try await made.closeWithEveryFileThere()
        let older = folder.appending(path: "older.db").path
        try FileManager.default.copyItem(atPath: path, toPath: older)
        let other = try SQLiteDatabase(path: older, file: .mustExist)
        try await other.write { tx in try tx.execute("UPDATE \"t\" SET \"x\" = 9") }
        try await other.closeWithEveryFileThere()

        let db = try SQLiteDatabase(path: path, file: .mustExist)
        try #require(try await db.readToRescueRowsByTheWriter(Self.rows) == [1])
        let latch = holds.latch()
        let held = holds.task { try await db.writeWithoutForeignKeys { _ in try latch.hold() } }
        try await latch.waitEntered()
        try FileManager.default.removeItem(atPath: path + "-wal")
        try #require(try await db.lostFiles().count == 1)
        // in its place, so that a page which is read anew is the other file's
        _ = try await shell("cp older.db test.db", in: folder)
        latch.release()
        #expect(try await refusal { try await held.value } == .byALoss(.commit))
        #expect(try await db.readToRescueRowsByTheWriter(Self.rows) == [1], "from the memory")
        await db.closeGivingUpLostFiles()
      }
    }
  }

  private enum NotOfAStatementHere: String, CaseIterable, CustomTestStringConvertible {
    case aStatementOfAnotherDatabase = "a statement of another database"
    case aCloseOfThisOne = "a close of this one"
    case theCommitOfAnotherCall = "the commit of another call"
    var testDescription: String { rawValue }

    func error(ofTheDatabaseAt path: String) throws -> SQLiteError {
      switch self {
      case .aStatementOfAnotherDatabase:
        try errorOfACall(
          .statement("SELECT 1"), extendedCode: 522, onDatabaseAt: path + ".another")
      case .aCloseOfThisOne: try errorOfACall(.close, extendedCode: 522, onDatabaseAt: path)
      case .theCommitOfAnotherCall:
        try errorOfACall(.commit, extendedCode: 522, onDatabaseAt: path)
      }
    }
  }

  /// Such an error names no statement that met the damage in this body.
  @Test(arguments: NotOfAStatementHere.allCases)
  private func damageThatIsKnownIsToldInPlaceOfADamageErrorOf(_ thrown: NotOfAStatementHere)
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        try await letSQLiteFindDamage(extendedCode: 11, in: db)
        let error = try thrown.error(ofTheDatabaseAt: path)
        let latch = holds.latch()
        let held = holds.task {
          try await db.write { _ in
            try latch.hold()
            throw error
          }
        }
        try await latch.waitEntered()
        let met = try await refusal { try await db.read { tx in _ = try Self.rows(tx) } }
        try #require(met == .byDamage(.statement, code: 11))
        latch.release()
        #expect(try await refusal { try await held.value } == .byDamage(.commit, code: 11))
        await db.closeGivingUpLostFiles()
      }
    }
  }

  #if os(Linux)
    /// Two files there, whose names differ in how the accent is written alone: a String takes them as one. On an Apple system they are one file.
    @Test func damageToldByAnErrorOfADatabaseWhoseNameIsTheSameToAStringIsNotThisOnes() async throws
    {
      try await withScratch { folder in
        try await withHolds { holds in
          let its = folder.appending(path: "caf\u{e9}.db").path
          let db = try SQLiteDatabase(
            path: its, file: .mustBeNew, busyTimeout: longerThanPatience)
          try await db.write { tx in
            try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
          }
          try await insertIntoT(1, in: db)
          try await letSQLiteFindDamage(extendedCode: 11, in: db)
          let error = try errorOfACall(
            .statement("SELECT 1"), extendedCode: 522,
            onDatabaseAt: try realPath(folder) + "/cafe\u{301}.db")
          let latch = holds.latch()
          let held = holds.task {
            try await db.write { _ in
              try latch.hold()
              throw error
            }
          }
          try await latch.waitEntered()
          let met = try await refusal { try await db.read { tx in _ = try Self.rows(tx) } }
          try #require(met == .byDamage(.statement, code: 11))
          latch.release()
          #expect(try await refusal { try await held.value } == .byDamage(.commit, code: 11))
          await db.closeGivingUpLostFiles()
        }
      }
    }
  #endif

  // A look that the system does not answer

  @Test(arguments: OrdinaryCall.allCases)
  func aCallWhoseLookIsNotAnsweredGivesNothingAndTheNextOneGoesThrough(_ call: OrdinaryCall)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let refusal = try errorOfACall(.lostFiles, extendedCode: 1802, onDatabaseAt: path)
      try await refusingTheLookForLostFiles(on: db) {
        await #expect(throws: refusal) { try await call(db) { tx in try Self.write2(tx) } }
        await #expect(throws: refusal, "in place of the body's own") {
          try await call(db) { _ in throw ThrownByTheBody() }
        }
      }
      #expect(db.lossMet == nil)
      #expect(try await call(db, Self.rows) == [1])
      try await db.closeWithEveryFileThere()
    }
  }
}
