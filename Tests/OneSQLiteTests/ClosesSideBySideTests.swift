import CSQLite
import Foundation
import OneSQLiteTesting
import TestSupport
import Testing

@testable import OneSQLite

/// Each has the turn of the owner of the closes until it returns, so nothing else of a close happens meanwhile.
extension Closing {
  private func untilNoCallIsLeft(of lanes: [Lane]) {
    while !lanes.allSatisfy(\.hasNoCall) { pause(.milliseconds(1)) }
  }

  fileprivate func letABoundPass(afterTheCallsOf lanes: [Lane], endedBy end: @Sendable () -> Void) {
    end()
    untilNoCallIsLeft(of: lanes)
    for number in callersNow { theBoundPassed(of: number) }
  }

  fileprivate func letABoundPass(
    beforeTheCallsOf lanes: [Lane], areEndedBy end: @Sendable () -> Void
  ) {
    for number in callersNow { theBoundPassed(of: number) }
    end()
    untilNoCallIsLeft(of: lanes)
  }

  /// The look has begun as this returns and is not made yet, and a connection of `readers` is held by `hold`, which the close waits for after the
  /// look.
  fileprivate func beginTheLookWithAConnectionHeld(
    of readers: Lane, andTheWriter writer: Lane, endingTheCallsBy end: @Sendable () -> Void,
    holding hold: @escaping @Sendable () throws -> Void
  ) -> Task<Result<Void, any Error>?, Never> {
    letABoundPass(afterTheCallsOf: [readers, writer], endedBy: end)
    let held = Task.detached { await readers.afterTheCalls { _ in Result { try hold() } } }
    while readers.hasNoCall { pause(.milliseconds(1)) }
    return held
  }
}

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

  /// The actor's turn is taken by another call of it once a close waits.
  private static func untilClosesWait(_ count: Int, for db: SQLiteDatabase) async throws {
    var waiting = 0
    try await until(
      { waiting == count }, after: { waiting = await db.closing.callersNow.count },
      awaiting: "\(count) closes to wait for the calls under way")
  }

  @Test func filesThatAreGivenUpAreSoForACloseThatHasBegunBefore() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, log) = try await Self.database(folder)
        let (writing, reading) = (holds.latch(), holds.latch())
        let written = holds.task {
          try await db.readToRescueRowsByTheWriter { _ in try writing.hold() }
        }
        try await writing.waitEntered()
        try FileManager.default.removeItem(atPath: log)
        let met = holds.task { await db.close(waitingAtMost: .seconds(100_000)) }
        try await Self.untilClosesWait(1, for: db)
        let held = holds.task {
          await db.readers.afterTheCalls { _ in Result { try reading.hold() } }
        }
        try await reading.waitEntered()
        let givenUp = holds.task { await db.closeGivingUpLostFiles() }
        try await until(
          { db.writer.stateNow.givesUpLostFiles },
          awaiting: "the writer to be told that the files are given up, with a reader held still")
        #expect(await db.close(waitingAtMost: .milliseconds(5)) == .stillOpenAsCallsRun)
        writing.release()
        try await written.value
        reading.release()
        try await held.value?.get()
        let lost = SQLiteLostFile(.log, path: log, loss: .missing)
        #expect(
          try await givenUp.value
            == .aFileWasLost(lossMet: SQLiteLossMet(looks: [.init(lost: [lost], notAnswered: [])])))
        #expect(try await met.value == .closed)
        #expect(try Self.openFiles(in: folder) == 0, "no connection stays open")
        await #expect(throws: SQLiteError.closed) { try await db.lostFiles() }
      }
    }
  }

  /// Nobody has told the owner of the closes yet that the last call has ended.
  @Test func aBoundThatPassesRightAfterTheLastCallEndedIsAnsweredByTheLook() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, _) = try await Self.database(folder)
        let write = holds.latch()
        let written = holds.task { try await db.write { _ in try write.hold() } }
        try await write.waitEntered()
        let met = holds.task { await db.close(waitingAtMost: .seconds(100_000)) }
        try await Self.untilClosesWait(1, for: db)
        await db.closing.letABoundPass(
          afterTheCallsOf: [db.readers, db.writer], endedBy: { write.release() })
        try await written.value
        #expect(try await met.value == .closed)
      }
    }
  }

  /// What tells of the end of the last call comes to a database that takes calls again.
  @Test func aBoundThatPassesRightBeforeTheLastCallEndsLeavesTheDatabaseOpen() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, _) = try await Self.database(folder)
        let write = holds.latch()
        let written = holds.task { try await db.write { _ in try write.hold() } }
        try await write.waitEntered()
        let met = holds.task { await db.close(waitingAtMost: .seconds(100_000)) }
        try await Self.untilClosesWait(1, for: db)
        await db.closing.letABoundPass(
          beforeTheCallsOf: [db.readers, db.writer], areEndedBy: { write.release() })
        try await written.value
        #expect(try await met.value == .stillOpenAsCallsRun)
        #expect(try await db.read { tx in try tx.values("SELECT \"x\" FROM \"t\"") } == [1, 2])
        #expect(await db.close() == .closed)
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
      // what the helper refuses ends an ordinary read too
      try await untilCloseBegan(refusing: { try await db.readToRescueRows { _ in } })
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
          try await db.readToRescueRows { tx in _ = try tx.rows("SELECT \"x\" FROM \"t\"") }
        }
      }
      #expect(ran.map(\.sql) == ["SELECT \"x\" FROM \"t\""])
      let again = try await statementsThatRan(on: db) {
        try await db.readToRescueRowsByTheWriter { tx in _ = try tx.rows("SELECT 2") }
      }
      #expect(again.map(\.sql) == ["SELECT 2"])
      await db.closeGivingUpLostFiles()
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// What comes after the look of a close, whose answer was that nothing is against it.
    enum MetAsTheConnectionsClose: String, CaseIterable, Codable {
      case aLoss, damage, aLookThatIsNotAnswered

      func befall(_ db: SQLiteDatabase, log: String) async throws {
        switch self {
        case .aLoss: try FileManager.default.removeItem(atPath: log)
        case .damage: _ = await db.writer.afterTheCalls { $0.damage?.note(SQLITE_CORRUPT) }
        case .aLookThatIsNotAnswered:
          _ = await db.writer.afterTheCalls { $0.isTheLookForLostFilesRefused = true }
        }
      }

      func isTheReason(_ why: SQLiteReasonToKeepTheLog, log: String) -> Bool {
        switch (self, why) {
        case (.aLoss, .aFileWasLost(let met)): met.looks.map { $0.lost.map(\.path) } == [[log]]
        case (.damage, .aFileIsDamaged(let error)):
          "\(error)".hasPrefix("SQLite failed (11): nothing was copied or deleted, as ")
        case (.aLookThatIsNotAnswered, .theLookFailed(let error)):
          "\(error)".hasPrefix("SQLite failed (1802)")
        default: false
        }
      }
    }

    /// Written by a program of which nothing else is wanted on the standard error, so that what is read is seen to be all of it.
    private static let lastWords = "the connections have ended\n"

    /// In a process of its own, for its standard error, on which nothing is said: each caller is told.
    @Test(arguments: MetAsTheConnectionsClose.allCases)
    func whatIsMetAfterTheLookOfACloseKeepsTheFilesOpenAndEachCallerIsTold(
      _ met: MetAsTheConnectionsClose
    ) async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) { [met = met as MetAsTheConnectionsClose] in
        try await withScratch { folder in
          try await withHolds { holds in
            let (db, log) = try await Self.database(folder)
            let file = String(log.dropLast(4))
            let write = holds.latch()
            let written = holds.task { try await db.write { _ in try write.hold() } }
            try await write.waitEntered()
            let closes = [holds.task { await db.close() }, holds.task { await db.close() }]
            try await Self.untilClosesWait(2, for: db)
            let reader = holds.latch()
            let held = await db.closing.beginTheLookWithAConnectionHeld(
              of: db.readers, andTheWriter: db.writer, endingTheCallsBy: { write.release() },
              holding: { try reader.hold() })
            try await written.value
            var isTheLookOver = false
            try await until(
              { isTheLookOver },
              after: { isTheLookOver = await db.readers.afterTheCalls { _ in } == nil },
              awaiting: "the readers to be told to close, which comes after the look")
            try await met.befall(db, log: log)
            let there = [file, log].map { FileManager.default.contents(atPath: $0) }
            reader.release()
            try await held.value?.get()
            let answers = [try await closes[0].value, try await closes[1].value]
            guard case .takesNoCallsAndKeepsItsFilesOpen(let why) = answers[0] else {
              throw TestSupportFailure("the first close gave \(answers[0])")
            }
            try #require(met.isTheReason(why, log: log), "\(why)")
            try #require(answers[1] == answers[0])
            try #require(await db.close() == answers[0])
            try #require(await db.closeGivingUpLostFiles() == why)
            try #require(await whyDatabasesStayOpen(at: file) == [why])
            await #expect(throws: SQLiteError.closed) { try await db.write { _ in } }
            try #require([file, log].map { FileManager.default.contents(atPath: $0) } == there)
            try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
          }
        }
        FileHandle.standardError.write(Data(Self.lastWords.utf8))
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(line.hasSuffix(Self.lastWords), "ended by \(ended.exitStatus), it says: \(line)")
      #expect(!line.contains("OneSQLite"), "ended by \(ended.exitStatus), it says: \(line)")
    }

    /// The system answers the look of the close and that of the connection that writes as it closes, and no later one. One look alone
    /// decides that a connection closes and that its log is copied, so what was closed has kept nothing.
    @Test func aCloseThatSaysClosedHasCopiedTheLog() async throws {
      try await withScratch { folder in
        let (db, log) = try await Self.database(folder)
        _ = await db.writer.afterTheCalls { $0.looksBeforeTheRefusal = 2 }
        #expect(await db.close() == .closed)
        #expect(await db.closeGivingUpLostFiles() == nil, "why the log was kept")
        #expect(!FileManager.default.fileExists(atPath: log))
        #expect(try Self.openFiles(in: folder) == 0, "no connection stays open")
      }
    }

    /// The last close told that the system did not answer, and it has answered since, where `answersInBetween`. Every connection is
    /// refused, as the system refuses them all: the look of a reader that closes is one that is answered too. In a process of its own, as
    /// the one above.
    @Test(arguments: [true, false])
    func aLookThatFailsAnewIsSaidWhereOneWasAnsweredSinceTheLastClose(answersInBetween: Bool)
      async throws
    {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) { [answersInBetween = answersInBetween as Bool] in
        try await withScratch { folder in
          let (db, _) = try await Self.database(folder)
          try #require(try await db.beginRefusingTheLookForLostFiles())
          guard case .stillOpenAsTheLookFailed = await db.close() else {
            throw TestSupportFailure("the close did not tell that the look failed")
          }
          if answersInBetween {
            await db.endRefusingTheLookForLostFiles()
            // by a reader, as any connection can be the one that is answered
            try #require(try await db.read { tx in try tx.lostFiles() } == [])
            try #require(try await db.beginRefusingTheLookForLostFiles())
          }
          try #require(db.lossMet == nil)
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
        }
        FileHandle.standardError.write(Data(Self.lastWords.utf8))
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(line.hasSuffix(Self.lastWords), "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains("Whether a file is lost the system did not say: SQLite failed (1802)")
          == answersInBetween, "ended by \(ended.exitStatus), it says: \(line)")
    }

    /// Of a `SQLiteDatabase` that is let go after a close that told its caller all that is known. In a process of its own, as the one above.
    @Test(arguments: MetAsTheConnectionsClose.allCases)
    func aWriterThatStaysOpenForWhatTheLastCloseToldSaysNothing(
      _ met: MetAsTheConnectionsClose
    ) async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) { [met = met as MetAsTheConnectionsClose] in
        try await withScratch { folder in
          let (db, log) = try await Self.database(folder)
          if met == .aLookThatIsNotAnswered {
            // of every connection, as a reader's look that is answered as it closes would be news
            try #require(try await db.beginRefusingTheLookForLostFiles())
          } else {
            try await met.befall(db, log: log)
          }
          let answer = await db.close()
          let isTold =
            switch answer {
            case .stillOpen, .stillOpenAsAFileIsDamaged, .stillOpenAsTheLookFailed: true
            default: false
            }
          try #require(isTold, "\(answer)")
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          try #require(try Self.openFiles(in: folder, of: "-wal") == 1, "the writer has it open")
        }
        FileHandle.standardError.write(Data(Self.lastWords.utf8))
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(line.hasSuffix(Self.lastWords), "ended by \(ended.exitStatus), it says: \(line)")
      #expect(!line.contains("OneSQLite"), "ended by \(ended.exitStatus), it says: \(line)")
    }

    /// The close told of a loss that a person's word then forgot. In a process of its own, as the one above.
    @Test func aWriterWhoseLossIsEqualToOneForgottenSinceTheLastCloseSaysSo() async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) {
        try await withScratch { folder in
          let (db, log) = try await Self.database(folder)
          try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
          let answer = await db.close()
          guard case .stillOpen(let told) = answer else {
            throw TestSupportFailure("the close gave \(answer)")
          }
          try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
          let judged = try #require(db.lossMet)
          try #require(try await db.forgetLossMetOnAPersonsWord(judged) == .forgotten)
          try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          try #require(db.lossMet == told, "it is the loss that the close told, to the letter")
        }
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        line.contains("was let go after a file of it was lost."),
        "ended by \(ended.exitStatus), it says: \(line)")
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
        line.contains("was let go after a file of it was lost."),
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
        line.contains("OneSQLite: a SQLiteDatabase was let go while a file of it"),
        "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains("Whether a file is lost the system did not say: SQLite failed (1802)"),
        "ended by \(ended.exitStatus), it says: \(line)")
    }
  #endif
}
