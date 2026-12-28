import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// The one place that remembers a loss, by the orders in which looks of several connections can note theirs. A question that is asked while
/// another look notes is made by asking the one inside the other.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct LossesNotedTests {
  private static func lost(_ kind: SQLiteLostFile.Kind, _ loss: SQLiteLostFile.Loss = .missing)
    -> SQLiteLostFile
  { SQLiteLostFile(kind, path: "/data/\(kind)", loss: loss) }

  /// Each way in which the three files can be lost at once.
  private static let allAnswers: [[SQLiteLostFile]] = {
    let database: [SQLiteLostFile?] = [
      nil, lost(.database), lost(.database, .replaced), lost(.database, .emptied),
    ]
    func beside(_ kind: SQLiteLostFile.Kind) -> [SQLiteLostFile?] {
      [nil, lost(kind), lost(kind, .replaced)]
    }
    return database.flatMap { file in
      beside(.log).flatMap { log in
        beside(.sharedMemory).map { index in [file, log, index].compactMap(\.self) }
      }
    }
    .filter { !$0.isEmpty }
  }()

  @Test func eachDifferentAnswerIsKeptOnceInTheOrderInWhichItFirstCame() throws {
    let losses = LossMet()
    #expect(try losses.look { [] } == [])
    #expect(losses.met == nil, "nothing is remembered of a look that found every file")
    #expect(Self.allAnswers.count == 35)
    for answer in Self.allAnswers { #expect(try losses.look { answer } == answer) }
    // again, and with the empty one among them twice
    for answer in Self.allAnswers.reversed() + [[], []] + Self.allAnswers {
      _ = try losses.look { answer }
    }
    #expect(losses.met?.answers == Self.allAnswers + [[]])
    #expect(losses.met?.answers.count == 36, "the most that a database can have to remember")
  }

  @Test func aLossThatIsNotedWhileAnotherLookAsksIsNoFileThatCameBack() throws {
    let losses = LossMet()
    let log = [Self.lost(.log)]
    let found = try losses.look { () throws(SQLiteError) in
      _ = try losses.look { log }
      return []
    }
    #expect(found == [])
    #expect(losses.met?.answers == [log])
    _ = try losses.look { [] }
    #expect(losses.met?.answers == [log, []], "the next look finds it back")
  }

  @Test func aLookThatFailsRemembersNothing() throws {
    let losses = LossMet()
    #expect(throws: SQLiteError.closed) {
      try losses.look { () throws(SQLiteError) in throw .closed }
    }
    #expect(losses.met == nil)
    _ = try losses.look { [Self.lost(.log)] }
    #expect(throws: SQLiteError.closed) {
      try losses.look { () throws(SQLiteError) in throw .closed }
    }
    #expect(losses.met?.answers == [[Self.lost(.log)]])
  }

  /// Also where that loss is one that is remembered already.
  @Test func aLossThatIsNotedAfterTheCountIsNotForgotten() throws {
    let losses = LossMet()
    let log = [Self.lost(.log)]
    let judged = SQLiteLossMet(answers: [log])
    _ = try losses.look { log }
    let count = losses.lossesNoted
    _ = try losses.look { log }
    #expect(
      losses.forget(judged, unlessALossWasNotedSince: count) == .lossFoundMeanwhile(judged))
    #expect(losses.met?.answers == [log])
    #expect(losses.forget(judged, unlessALossWasNotedSince: losses.lossesNoted) == .forgotten)
    #expect(losses.met == nil)
  }

  /// A look that had begun before the person's word, with its loss remembered then, brings no empty answer into a memory that has none.
  @Test func anEmptyAnswerThatComesAfterTheForgettingIsNoLoss() throws {
    let losses = LossMet()
    let judged = SQLiteLossMet(answers: [[Self.lost(.log)]])
    _ = try losses.look { [Self.lost(.log)] }
    _ = try losses.look { () throws(SQLiteError) in
      #expect(losses.forget(judged, unlessALossWasNotedSince: losses.lossesNoted) == .forgotten)
      return []
    }
    #expect(losses.met == nil)
  }

  /// The person has judged what was met before the call. It waits behind a write while another call finds a loss, whose file is back by its turn.
  @Test func aLossThatIsFoundWhileTheForgettingWaitsForItsTurnIsNotForgotten() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let log = try realPath(folder) + "/test.db-wal"
        func isAwayForALook() async throws -> [SQLiteLostFile] {
          try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
          let lost = try await db.lostFiles()
          try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
          return lost
        }
        let judged = try await isAwayForALook()
        let shown = SQLiteLossMet(answers: [judged])
        let latch = holds.latch()
        let write = holds.task { try await db.write { _ in try latch.hold() } }
        try await latch.waitEntered()
        let forgetting = holds.task { try await db.forgetLossMetOnAPersonsWord(shown) }
        try await until(
          { db.writer.stateNow.callsThatWait == 1 }, awaiting: "the forgetting behind the write")
        #expect(try await isAwayForALook() == judged)
        latch.release()
        try await write.value
        let met = SQLiteLossMet(answers: [judged, []])
        #expect(try await forgetting.value == .lossFoundMeanwhile(met))
        #expect(db.lossMet == met)
        #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
        try await db.closeWithEveryFileThere()
      }
    }
  }
}
