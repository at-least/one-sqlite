import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// `close(waitingAtMost:)`, and what a close that gives lost files up says it gave up.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct CloseWithABoundTests {
  /// For a bound that is to pass while a call hangs.
  private static let short = Duration.milliseconds(5)
  /// For one that is not to pass before the test is over.
  private static let long = Duration.seconds(100_000)

  /// The row 1 is in the file, and the row 2 in the log alone.
  private static func database(_ folder: URL) async throws -> SQLiteDatabase {
    let db = try await freshDatabase(folder)
    try await add(1, to: db)
    try await db.emptyWriteAheadLog()
    try await add(2, to: db)
    return db
  }

  private static func add(_ row: Int, to db: SQLiteDatabase) async throws {
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(row))") }
  }

  private static func rowsNow(_ db: SQLiteDatabase) async throws -> [Int] {
    try await db.read { tx in try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"") }
  }

  private static func deleteTheLog(in folder: URL) throws -> SQLiteLostFile {
    let log = try realPath(folder) + "/test.db-wal"
    try FileManager.default.removeItem(atPath: log)
    return SQLiteLostFile(.log, path: log, loss: .missing)
  }

  private static func isOpenHere(_ folder: URL) throws -> Bool {
    try openPaths().contains { $0.contains(folder.lastPathComponent) }
  }

  @Test func aReadThatHangsHoldsUpACloseNoLongerThanItsBoundAndNothingElseAfterIt() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await Self.database(folder)
        let read = try await holds.reads(1, of: db)
        #expect(await db.close(waitingAtMost: Self.short) == .stillOpenAsCallsRun)
        #expect(await db.close(waitingAtMost: .zero) == .stillOpenAsCallsRun)
        #expect(await db.close(waitingAtMost: .seconds(-1)) == .stillOpenAsCallsRun)
        let copy = folder.appending(path: "copy.db").path
        try await db.writeCopy(to: copy)
        #expect(try await rows(ofDatabaseAt: copy) == [1, 2])
        try await Self.add(3, to: db)
        #expect(try await Self.rowsNow(db) == [1, 2, 3])
        try await read.end()
        #expect(await db.close(waitingAtMost: Self.long) == .closed)
        #expect(try !Self.isOpenHere(folder))
        #expect(await db.close(waitingAtMost: .zero) == .closed)
        #expect(await db.close() == .closed)
      }
    }
  }

  @Test func aWriteThatHangsHoldsUpACloseNoLongerThanItsBoundAndIsNotStopped() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await Self.database(folder)
        let write = try await holds.theWriter(of: db)
        #expect(await db.close(waitingAtMost: Self.short) == .stillOpenAsCallsRun)
        let copy = folder.appending(path: "copy.db").path
        try await db.writeCopy(to: copy)
        #expect(try await rows(ofDatabaseAt: copy) == [1, 2])
        #expect(try await Self.rowsNow(db) == [1, 2])
        try await write.end()
        try await Self.add(3, to: db)
        #expect(await db.close(waitingAtMost: Self.long) == .closed)
        #expect(try await rows(ofDatabaseAt: folder.appending(path: "test.db").path) == [1, 2, 3])
      }
    }
  }

  @Test func aBoundOfZeroClosesADatabaseWithNoCallUnderWay() async throws {
    try await withScratch { folder in
      let db = try await Self.database(folder)
      #expect(await db.close(waitingAtMost: .zero) == .closed)
      #expect(try !Self.isOpenHere(folder))
    }
  }

  @Test func theDatabaseTakesCallsAgainOnceTheLastOfTwoBoundsHasPassed() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await Self.database(folder)
        let read = try await holds.reads(1, of: db)
        let answers = [Self.short, Self.short * 4].map { bound in
          holds.task { await db.close(waitingAtMost: bound) }
        }
        for answer in answers { #expect(try await answer.value == .stillOpenAsCallsRun) }
        #expect(try await Self.rowsNow(db) == [1, 2])
        try await read.end()
        #expect(await db.close() == .closed)
      }
    }
  }

  @Test(arguments: [nil, CloseWithABoundTests.long])
  func aCloseThatIsAnsweredAtItsBoundLeavesAnotherWaitingAndTheDatabaseRefusing(
    _ other: Duration?
  ) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await Self.database(folder)
        let read = try await holds.reads(1, of: db)
        let waits = holds.task {
          if let other { await db.close(waitingAtMost: other) } else { await db.close() }
        }
        try await untilCloseBegan(refusing: { try await db.read { _ in } })
        #expect(await db.close(waitingAtMost: Self.short) == .stillOpenAsCallsRun)
        #expect(await db.close(waitingAtMost: .zero) == .stillOpenAsCallsRun)
        await #expect(throws: SQLiteError.closed) { try await db.read { _ in } }
        try await read.end()
        #expect(try await waits.value == .closed)
      }
    }
  }

  @Test func aLossThatIsMetAfterTheBoundIsFoundByTheNextClose() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await Self.database(folder)
        let read = try await holds.reads(1, of: db)
        #expect(await db.close(waitingAtMost: Self.short) == .stillOpenAsCallsRun)
        let lost = try Self.deleteTheLog(in: folder)
        #expect(await db.close(waitingAtMost: Self.short) == .stillOpenAsCallsRun)
        #expect(db.lossMet == nil, "a close that was called off has looked at nothing")
        try await read.end()
        let met = lossMet(afterLooksThatNamed: [lost])
        #expect(await db.close(waitingAtMost: Self.long) == .stillOpen(lossMet: met))
        let rows: [Int] = try await db.readToRescueRows { tx in
          try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
        }
        #expect(rows == [1, 2])
        #expect(await db.closeGivingUpLostFiles() == .aFileWasLost(lossMet: met))
      }
    }
  }

  @Test func aCloseThatGivesUpNothingSaysSo() async throws {
    try await withScratch { folder in
      let db = try await Self.database(folder)
      #expect(await db.closeGivingUpLostFiles() == nil)
      #expect(await db.closeGivingUpLostFiles() == nil)
      #expect(try !Self.isOpenHere(folder))
    }
  }

  @Test func aCloseThatGivesUpALossThatIsAtItsPathAgainSaysWhichItWas() async throws {
    try await withScratch { folder in
      let db = try await Self.database(folder)
      let log = try realPath(folder) + "/test.db-wal"
      try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
      let lost = try await db.lostFiles()
      try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
      let why = SQLiteReasonToKeepTheLog.aFileWasLost(
        lossMet: lossMet(afterLooksThatNamed: lost, []))
      #expect(await db.closeGivingUpLostFiles() == why)
      #expect(await db.closeGivingUpLostFiles() == why, "a later one says the same")
      #expect(await db.close() == .closed)
      #expect(db.lossMet == lossMet(afterLooksThatNamed: lost, []))
    }
  }

  @Test func aCloseThatGivesUpADamagedFileSaysWhatWasMetAndNotThatNothingWasClosed() async throws {
    try await withScratch { folder in
      let db = try await Self.database(folder)
      try await letSQLiteFindDamage(extendedCode: 11, in: db)
      await #expect(throws: SQLiteError.self) { try await Self.rowsNow(db) }
      let why = try #require(await db.closeGivingUpLostFiles())
      guard case .aFileIsDamaged(.failed(let failure)) = why else {
        Issue.record(
          "closeGivingUpLostFiles() gave \(why), wanted .aFileIsDamaged with .failed in it")
        return
      }
      #expect(failure.isOfDamagedFiles)
      #expect(failure.step == .close)
      #expect(failure.message.hasPrefix("nothing was copied or deleted, as "), "\(failure.message)")
      #expect(try !Self.isOpenHere(folder))
    }
  }

  @Test func aCloseThatGivesUpALookThatWasNotAnsweredSaysSo() async throws {
    try await withScratch { folder in
      let db = try await Self.database(folder)
      let refusal = try errorOfACall(
        .lostFiles, extendedCode: 1802, onDatabaseAt: try realPath(folder) + "/test.db")
      let why = try await refusingTheLookForLostFiles(on: db) { await db.closeGivingUpLostFiles() }
      #expect(why == .theLookFailed(refusal))
      #expect(try !Self.isOpenHere(folder))
    }
  }
}
