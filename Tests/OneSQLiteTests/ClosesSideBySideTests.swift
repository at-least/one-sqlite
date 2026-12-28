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
      try await withHolds { holds in
        let (db, log) = try await Self.database(folder)
        let (writing, reading) = (holds.latch(), holds.latch())
        let written = holds.task { try await db.write { _ in try writing.hold() } }
        try await writing.waitEntered()
        try FileManager.default.removeItem(atPath: log)
        let met = holds.task { await db.close() }
        try await Self.untilTheLookOfACloseWaits(for: db)
        let held = holds.task {
          await db.readers.afterTheCalls { _ in Result { try reading.hold() } }
        }
        try await reading.waitEntered()
        let givenUp = holds.task { await db.closeGivingUpLostFiles() }
        try await until(
          { db.writer.stateNow.givesUpLostFiles },
          awaiting: "the writer to be told that the files are given up, with a reader held still")
        writing.release()
        try await written.value
        reading.release()
        try await held.value?.get()
        try await givenUp.value
        #expect(try await met.value == .closed)
        #expect(try Self.openFiles(in: folder) == 0, "no connection stays open")
        await #expect(throws: SQLiteError.closed) { try await db.lostFiles() }
      }
    }
  }

  /// A close that begins while one of the two helpers of OneSQLiteTesting's goes from the writer to the readers, and that leaves the
  /// database open: `begin` waits for the reader that a read holds. `body` is given the answer of that close.
  private static func whileACloseBegins<T: Sendable>(
    of db: SQLiteDatabase, whenTheWriter hasBegun: @escaping @Sendable (Connection) -> Bool,
    _ helper: @escaping @Sendable (Task<SQLiteClose, Never>) async throws -> T
  ) async throws -> T {
    try await withHolds { holds in
      let held = try await holds.reads(1, of: db)
      let (closes, close) = AsyncStream.makeStream(of: Void.self)
      let met = holds.keep(
        Task {
          for await _ in closes {}
          return await db.close()
        })
      let helped = holds.task { try await helper(met) }
      var hasTheWriter = false
      try await until(
        { hasTheWriter }, after: { hasTheWriter = await db.writer.afterTheCalls(hasBegun) == true },
        awaiting: "the helper to have the writer")
      close.finish()
      try await untilCloseBegan(refusing: { try await db.read { _ in } })
      try await held.end()
      return try await helped.value
    }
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
          let answer = await close.value
          guard case .stillOpen = answer else {
            Issue.record("db.close() gave \(answer), wanted .stillOpen, as the log is lost")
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
          try await withHolds { holds in
            let (db, log) = try await Self.database(folder)
            let file = String(log.dropLast(4))
            let written = try await holds.write(of: db)
            let first = holds.task { await db.close() }
            try await Self.untilTheLookOfACloseWaits(for: db)
            let second = holds.task { await db.close() }
            let taken = holds.task {
              await db.writer.afterTheCalls { _ in
                Result { try FileManager.default.removeItem(atPath: log) }
              }
            }
            try await until(
              { db.writer.stateNow.callsThatWait == 2 },
              awaiting: "the loss to wait behind the look")
            let there = FileManager.default.contents(atPath: file)
            try await written.end()
            try await taken.value?.get()
            let met = try await [first.value, second.value]
            try #require(met == [.closed, .closed])
            await #expect(throws: SQLiteError.closed) { try await db.write { _ in } }
            try #require(FileManager.default.contents(atPath: file) == there)
            try #require(!FileManager.default.fileExists(atPath: log))
            try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
          }
        }
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        line.contains(
          "OneSQLite: a SQLiteDatabase was let go, or closed, after a file of it was lost."),
        "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains("test.db-wal` any more"), "ended by \(ended.exitStatus), it says: \(line)")
    }

    /// Of a `SQLiteDatabase` that nobody closed, whose log is at its path again. In a process of its own, as the one above.
    @Test func aWriterWhoseLostFileWasFoundAgainStaysOpenAndSaysSo() async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) {
        try await withScratch { folder in
          let (db, log) = try await Self.database(folder)
          let paths = [String(log.dropLast(4)), log]
          try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
          try #require(try await db.lostFiles().map(\.kind) == [.log])
          try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
          let there = paths.map { FileManager.default.contents(atPath: $0) }
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          try #require(paths.map { FileManager.default.contents(atPath: $0) } == there)
          try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
        }
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        line.contains("was let go, or closed, after a file of it was lost."),
        "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains("test.db-wal` any more, then no file was lost any more"),
        "ended by \(ended.exitStatus), it says: \(line)")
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
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        line.contains("OneSQLite: a SQLiteDatabase was let go, or closed, while a file of it"),
        "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains("Whether a file is lost the system did not say: SQLite failed (1802)"),
        "ended by \(ended.exitStatus), it says: \(line)")
    }
  #endif
}
