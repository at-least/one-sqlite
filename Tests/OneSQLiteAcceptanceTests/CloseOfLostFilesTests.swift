import Foundation
import OneSQLite
import TestSupport
import Testing

/// SQLite copies the log into the file as the last connection closes, and deletes the log by its path. Where a file is lost that
/// is the log or the file of another, or the last place where the rows are.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct CloseOfLostFilesTests {
  /// The first row in the file, the second in the log alone.
  private func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let db = try await freshDatabase(folder)
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
    return (db, try realPath(folder) + "/test.db")
  }

  private func atThePath(_ path: String) -> [Data?] {
    ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
  }

  @Test(arguments: FateOfTheFiles.allCases)
  func aCloseWithALostFileNamesItAndLeavesTheDatabaseOpenAndThePathAsItWas(_ fate: FateOfTheFiles)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let lost = try fate.befall(path)
      let there = atThePath(path)
      #expect(await db.close() == .stillOpen(lossMet: lossMet(afterLooksThatNamed: lost)))
      #expect(atThePath(path) == there)
      #expect(try await db.lostFiles() == lost, "the readers and the writer take calls again")
      #expect(try await refusal { try await insertIntoT(3, in: db) } == .byALoss(.beginWrite))
      #expect(atThePath(path) == there)
      await db.closeGivingUpLostFiles()
      #expect(atThePath(path) == there)
      await #expect(throws: SQLiteError.closed) { try await db.lostFiles() }
      #expect(await db.close() == .closed, "it was closed before")
    }
  }

  @Test(arguments: FateOfTheFiles.allCases)
  func theLogIsNotEmptiedWhereAFileIsLost(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let lost = try fate.befall(path)
      let there = atThePath(path)
      let met = lossMet(afterLooksThatNamed: lost)
      let refused = await #expect(
        throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
      ) {
        try await db.emptyWriteAheadLog()
      }
      #expect(atThePath(path) == there)
      #expect(
        refused?.description.hasPrefix(
          "the write-ahead log was not emptied, as a file of this open database was lost. This program may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database in their order; the path they call F is `\(path)`, and the path they call L is `\(path)-wal`. What was lost: "
        ) == true, "\(refused.map { "\($0)" } ?? "nothing")")
      await db.closeGivingUpLostFiles()
    }
  }

  /// A program that opened the path after both files were deleted has made a database there, and may have ended by now without a close:
  /// its log is the only place where its rows are.
  @Test func aCloseLeavesTheLogOfAnotherDatabaseThatCameToThePath() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let place = folder.appending(path: "other")
      try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
      let (other, itsPath) = try await database(place)
      for end in ["", "-wal"] {
        try FileManager.default.copyItem(atPath: itsPath + end, toPath: path + end + ".new")
        try #require(unsafe rename(path + end + ".new", path + end) == 0)
      }
      try await other.closeWithEveryFileThere()
      let there = atThePath(path)
      await db.closeGivingUpLostFiles()
      #expect(atThePath(path) == there)
      try FileManager.default.removeItem(atPath: path + "-shm")
      #expect(try await rows(ofDatabaseAt: path) == [1, 2])
    }
  }

  @Test func aCloseRunsTheCallsMadeBeforeItAndThenLooks() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await database(folder)
        let (reading, writing) = (holds.latch(), holds.latch())
        let read = holds.task { try await db.read { _ in try reading.hold() } }
        let written = holds.task {
          try await db.write { tx in
            try writing.hold()
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (3)")
          }
        }
        try await reading.waitEntered()
        try await writing.waitEntered()
        let met = holds.task { await db.close() }
        try await untilCloseBegan(refusing: { _ = try await db.lostFiles() })
        await #expect(throws: SQLiteError.closed) { try await db.lostFiles() }
        // lost only now, so that a look before the calls had run would find none
        try FileManager.default.removeItem(atPath: path + "-wal")
        reading.release()
        writing.release()
        // each looked as its body ended
        let (ofTheRead, ofTheWrite) = (
          try await refusal { try await read.value }, try await refusal { try await written.value }
        )
        #expect(ofTheRead == .byALoss(.endRead))
        #expect(ofTheWrite == .byALoss(.commit))
        #expect(
          try await met.value
            == .stillOpen(
              lossMet: lossMet(afterLooksThatNamed: [
                SQLiteLostFile(.log, path: path + "-wal", loss: .missing)
              ])))
        #expect(try await rescuedRowCountOfT(in: db) == 2)
        await db.closeGivingUpLostFiles()
      }
    }
  }

  @Test func eachOfSeveralClosesAtOnceIsToldWhatBecameOfTheDatabase() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let log = path + "-wal"
      try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
      // one `async let` for each: those of one array literal would be called one after the other
      async let firstWithALoss = db.close()
      async let secondWithALoss = db.close()
      async let thirdWithALoss = db.close()
      let lost = [SQLiteLostFile(.log, path: log, loss: .missing)]
      let stillOpen = SQLiteClose.stillOpen(lossMet: lossMet(afterLooksThatNamed: lost))
      let withALoss = await [firstWithALoss, secondWithALoss, thirdWithALoss]
      #expect(withALoss == [stillOpen, stillOpen, stillOpen])
      try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
      let there = atThePath(path)
      let foundAgain = SQLiteClose.stillOpen(lossMet: lossMet(afterLooksThatNamed: lost, []))
      #expect(await db.close() == foundAgain)
      #expect(atThePath(path) == there)
      #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
      async let firstWithNone = db.close()
      async let secondWithNone = db.close()
      async let thirdWithNone = db.close()
      let withNone = await [firstWithNone, secondWithNone, thirdWithNone]
      #expect(withNone == [.closed, .closed, .closed])
      #expect(await db.close() == .closed, "a call on a closed database")
      #expect(atThePath(path)[1] == nil)
      #expect(try await rows(ofDatabaseAt: path) == [1, 2])
    }
  }
}
