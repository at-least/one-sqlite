import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// What `vacuum()` leaves of a database whose file was emptied, or whose length the system does not say.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct EmptiedFileTests {
  private static func write(_ word: String, into db: SQLiteDatabase) async throws {
    try await db.write { tx in try tx.execute("INSERT INTO \"n\" (\"body\") VALUES (\(word))") }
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
      #expect(try await db.readToRescueRows(LongLogThatWasCopied.words) == ["from before"])
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aVacuumWhileTheSystemDoesNotSayHowLongTheFileIsLeavesTheFileAsItWas() async throws {
    try await withScratch { folder in
      let (db, path) = try await LongLogThatWasCopied.database(folder)
      try await refusingTheLookForLostFiles(on: db) {
        let before = try Data(contentsOf: URL(filePath: path))
        #expect(try await db.vacuum() == false)
        #expect(try Data(contentsOf: URL(filePath: path)) == before)
      }
      #expect(try await db.vacuum() == true)
      #expect(try await LongLogThatWasCopied.words(inTheFileAlone: path) == ["from before"])
      try await db.closeWithEveryFileThere()
    }
  }
}
