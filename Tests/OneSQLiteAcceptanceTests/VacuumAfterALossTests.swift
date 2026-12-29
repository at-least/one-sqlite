import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// `vacuum()` looks for lost files before it begins, and rebuilds nothing where one was lost, or where the system does not answer. What is
/// lost after that look it does not see.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct VacuumAfterALossTests {
  @Test(arguments: FateOfTheFiles.allCases)
  func aVacuumFindsTheLossItselfAndRebuildsNothing(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      try await insertIntoT(1, in: db)
      _ = try fate.befall(path)
      func files() -> [Data?] {
        ["", "-wal"].map { try? Data(contentsOf: URL(filePath: path + $0)) }
      }
      let before = files()
      for call in ["the first", "the second"] {
        let refused = try await refusal { try await db.vacuum() }
        #expect(refused == .byALoss(.vacuum), "\(call)")
      }
      #expect(files() == before)
      #expect(db.lossMet != nil, "its look is noted, so reads and writes are refused after it")
      await db.closeGivingUpLostFiles()
    }
  }

  /// By the memory of the database alone: a look made now finds every file.
  @Test func aVacuumIsRefusedAlsoOnceTheLostFileIsBack() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      #expect(try await db.lostFiles().count == 1)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
      #expect(try await db.lostFiles() == [])
      #expect(try await refusal { try await db.vacuum() } == .byALoss(.vacuum))
      await db.closeGivingUpLostFiles()
    }
  }

  enum LostAfterTheLook: CaseIterable { case byBeingEmptied, byBeingMoved }

  /// The look is made before VACUUM waits for the lock of another program, and none after it.
  @Test(arguments: LostAfterTheLook.allCases)
  func aVacuumWhoseFileIsLostAfterItsLookCopiesIntoTheFileItHasUnlessThatWasEmptied(
    _ lost: LostAfterTheLook
  ) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await LongLogThatWasCopied.database(folder)
        try await db.write { tx in try tx.execute("DELETE FROM \"big\"") }
        let other = try SQLiteDatabase(path: path, file: .mustExist)
        let held = try await holds.write(of: other)
        let waiting = holds.keep(try await callWaitingForALock { try await db.vacuum() })
        #expect(db.lossMet == nil)
        let file: String
        switch lost {
        case .byBeingEmptied:
          file = path
          try #require(unsafe truncate(path, 0) == 0)
        case .byBeingMoved:
          file = path + ".moved"
          try FileManager.default.moveItem(atPath: path, toPath: file)
        }
        #expect(try await refusal { try await held.end() } == .byALoss(.commit))
        let hasItsNewSize = try await waiting.value
        let size = try Data(contentsOf: URL(filePath: file)).count
        switch lost {
        case .byBeingEmptied:
          #expect(!hasItsNewSize)
          #expect(size == 0)
        case .byBeingMoved:
          #expect(hasItsNewSize)
          #expect(size < 100_000, "the 400,000 bytes of the row that was deleted are cut off")
          #expect(
            try await LongLogThatWasCopied.words(inTheFileAlone: file) == ["from before"])
        }
        let words = try await db.readToRescueRows(LongLogThatWasCopied.words)
        #expect(words == ["from before"])
        #expect(try await refusal { try await db.vacuum() } == .byALoss(.vacuum))
        await other.closeGivingUpLostFiles()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  @Test func aVacuumWhileTheSystemDoesNotAnswerRebuildsNothingAndThrowsWhatTheLookThrows()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      try await refusingTheLookForLostFiles(on: db) {
        let files = ["", "-wal"].map { URL(filePath: path + $0) }
        let before = try files.map { try Data(contentsOf: $0) }
        let ofTheLook = await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
        let ofTheVacuum = await #expect(throws: SQLiteError.self) { try await db.vacuum() }
        #expect(ofTheVacuum == ofTheLook)
        #expect(try files.map { try Data(contentsOf: $0) } == before)
      }
      #expect(try await db.vacuum() == true)
      #expect(try await LongLogThatWasCopied.words(inTheFileAlone: path) == ["from before"])
      try await db.closeWithEveryFileThere()
    }
  }
}
