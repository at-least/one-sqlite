import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// The order of the calls, and of a loss, is made by what the threads of the connections are held in: the writer's by a write, so that
/// the look of a close waits behind it, and a reader's by work that comes after the close has seen every read end.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct ClosesSideBySideTests {
  /// The row 1 is in the file, and the row 2 in the log alone.
  private static func database(_ folder: URL) async throws -> (SQLiteDatabase, log: String) {
    let db = try await freshDatabase(folder)
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
    return (db, try realPath(folder) + "/test.db-wal")
  }

  private static func openFiles(in folder: URL, of name: String = "") throws -> Int {
    try openPaths().count { $0.contains(folder.lastPathComponent) && $0.contains(name) }
  }

  private static func untilTheLookOfACloseWaits(for db: SQLiteDatabase) async throws {
    try await until(
      { db.writer.stateNow.callsThatWait == 1 },
      awaiting: "the look of close() to wait behind the write that holds the writer")
  }

  @Test func filesThatAreGivenUpAreSoForACloseThatHasBegunBefore() async throws {
    try await withScratch { folder in
      let (db, log) = try await Self.database(folder)
      let (writing, reading) = (Latch(), Latch())
      async let written: Void = db.write { _ in try writing.hold() }
      try await writing.waitEntered()
      try FileManager.default.removeItem(atPath: log)
      async let met = db.close()
      try await Self.untilTheLookOfACloseWaits(for: db)
      async let held = db.readers.afterTheCalls { _ in Result { try reading.hold() } }
      try await reading.waitEntered()
      async let givenUp: Void = db.closeGivingUpLostFiles()
      try await until(
        { db.writer.stateNow.givesUpLostFiles },
        awaiting: "the writer to be told that the files are given up, with a reader held still")
      writing.release()
      try await written
      reading.release()
      try await held?.get()
      await givenUp
      #expect(await met == .closed)
      #expect(try Self.openFiles(in: folder) == 0, "no connection stays open")
      await #expect(throws: SQLiteError.closed) { try await db.lostFiles() }
    }
  }
}
