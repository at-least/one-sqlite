import Foundation
import OneSQLiteTesting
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

  /// A close that begins while one of the two helpers of OneSQLiteTesting's goes from the writer to the readers, and that leaves the
  /// database open: `begin` waits for the reader that a read holds. `body` is given the answer of that close.
  private static func whileACloseBegins<T: Sendable>(
    of db: SQLiteDatabase, whenTheWriter hasBegun: @escaping @Sendable (Connection) -> Bool,
    _ helper: @escaping @Sendable (Task<SQLiteClose, Never>) async throws -> T
  ) async throws -> T {
    let reading = Latch()
    async let held: Void = db.read { _ in try reading.hold() }
    try await reading.waitEntered()
    let (closes, close) = AsyncStream.makeStream(of: Void.self)
    let met = Task {
      for await _ in closes {}
      return await db.close()
    }
    async let helped = helper(met)
    var hasTheWriter = false
    try await until(
      { hasTheWriter }, after: { hasTheWriter = await db.writer.afterTheCalls(hasBegun) == true },
      awaiting: "the helper to have the writer")
    close.finish()
    try await untilCloseBegan(refusing: { try await db.read { _ in } })
    reading.release()
    try await held
    return try await helped
  }

  @Test func aCloseThatBeginsWhileTheLookIsBeingRefusedLeavesNoConnectionRefusing() async throws {
    try await withScratch { folder in
      let (db, log) = try await Self.database(folder)
      let refusal = try errorOfACall(
        .lostFiles, extendedCode: 1802, onDatabaseAt: String(log.dropLast(4)))
      let met = try await Self.whileACloseBegins(
        of: db, whenTheWriter: { $0.isTheLookForLostFilesRefused }
      ) { close in
        try await refusingTheLookForLostFiles(on: db) { await close.value }
      }
      #expect(met == .stillOpenAsTheLookFailed(refusal))
      #expect(await db.close() == .closed)
      #expect(try Self.openFiles(in: folder) == 0, "no connection stays open")
    }
  }

  @Test func aCloseThatBeginsWhileTheStatementsAreBegunToBeNotedLeavesNoConnectionNoting()
    async throws
  {
    try await withScratch { folder in
      let (db, log) = try await Self.database(folder)
      try FileManager.default.removeItem(atPath: log)
      let ran = try await Self.whileACloseBegins(
        of: db, whenTheWriter: { $0.statementNotes != nil }
      ) { close in
        try await statementsThatRan(on: db) {
          guard case .stillOpen = await close.value else {
            Issue.record("the close let the database go, whose log is lost")
            return
          }
          try await db.read { tx in _ = try tx.rows("SELECT \"x\" FROM \"t\"") }
        }
      }
      #expect(ran.map(\.sql) == ["SELECT \"x\" FROM \"t\""])
      let again = try await statementsThatRan(on: db) {
        try await db.write { tx in _ = try tx.rows("SELECT 2") }
      }
      #expect(again.map(\.sql) == ["SELECT 2"])
      await db.closeGivingUpLostFiles()
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// In a process of its own, for its standard error.
    @Test func aFileThatIsLostAfterTheLookOfACloseStaysOpen() async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) {
        try await withScratch { folder in
          let (db, log) = try await Self.database(folder)
          let file = String(log.dropLast(4))
          let writing = Latch()
          async let written: Void = db.write { _ in try writing.hold() }
          try await writing.waitEntered()
          async let first = db.close()
          try await Self.untilTheLookOfACloseWaits(for: db)
          async let second = db.close()
          async let taken = db.writer.afterTheCalls { _ in
            Result { try FileManager.default.removeItem(atPath: log) }
          }
          try await until(
            { db.writer.stateNow.callsThatWait == 2 }, awaiting: "the loss to wait behind the look")
          let there = FileManager.default.contents(atPath: file)
          writing.release()
          try await written
          try await taken?.get()
          let met = await [first, second]
          try #require(met == [.closed, .closed])
          await #expect(throws: SQLiteError.closed) { try await db.write { _ in } }
          try #require(FileManager.default.contents(atPath: file) == there)
          try #require(!FileManager.default.fileExists(atPath: log))
          try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
        }
      }
      let line = String(decoding: ended.standardErrorContent, as: UTF8.self)
      #expect(
        line.contains(
          "OneSQLite: a SQLiteDatabase was let go, or closed, while a file of it is lost."),
        "\(line)")
      #expect(line.contains("test.db-wal` any more"), "\(line)")
    }

    /// Of a `SQLiteDatabase` that nobody closed, where the system does not answer. In a process of its own, as the one above.
    @Test func aWriterThatCannotLearnWhetherAFileIsLostStaysOpenAndSaysSo() async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) {
        try await withScratch { folder in
          let (db, log) = try await Self.database(folder)
          let file = String(log.dropLast(4))
          let paths = [file, log]
          let there = paths.map { FileManager.default.contents(atPath: $0) }
          _ = await db.writer.afterTheCalls { $0.isTheLookForLostFilesRefused = true }
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          try #require(paths.map { FileManager.default.contents(atPath: $0) } == there)
          try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
        }
      }
      let line = String(decoding: ended.standardErrorContent, as: UTF8.self)
      #expect(
        line.contains("OneSQLite: a SQLiteDatabase was let go, or closed, while a file of it"),
        "\(line)")
      #expect(
        line.contains("Whether a file is lost the system did not say: SQLite failed (1802)"),
        "\(line)")
    }
  #endif
}
