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

  /// A look as `LossMet` is given one.
  private static func look(
    lost: [SQLiteLostFile] = [], notAnswered: [SQLiteLostFile.Kind] = []
  ) -> LookMade {
    LookMade(look: SQLiteLookForLostFiles(lost: lost, notAnswered: notAnswered), refusal: nil)
  }

  /// All that a look can learn of the three files.
  private static let allLooks: [LookMade] = {
    enum Learned {
      case there, notAnswered
      case lost(SQLiteLostFile.Loss)
    }
    let ofEach: [Learned] = [.there, .lost(.missing), .lost(.replaced), .notAnswered]
    return (ofEach + [.lost(.emptied)]).flatMap { file in
      ofEach.flatMap { log in
        ofEach.map { index in
          var (lost, notAnswered): ([SQLiteLostFile], [SQLiteLostFile.Kind]) = ([], [])
          for (kind, learned) in zip(SQLiteLostFile.Kind.allCases, [file, log, index]) {
            switch learned {
            case .there: break
            case .notAnswered: notAnswered.append(kind)
            case .lost(let loss): lost.append(Self.lost(kind, loss))
            }
          }
          return look(lost: lost, notAnswered: notAnswered)
        }
      }
    }
  }()

  @Test func eachDifferentLookIsKeptOnceInTheOrderInWhichItFirstCame() {
    let losses = LossMet()
    _ = losses.look { Self.look() }
    _ = losses.look { Self.look(notAnswered: [.log]) }
    #expect(losses.met == nil, "nothing is remembered of looks that named no lost file")
    let first = Self.look(lost: [Self.lost(.log)])
    // again and again, in another order
    for made in [first] + Self.allLooks + Self.allLooks.reversed() { _ = losses.look { made } }
    let looks = [first.look] + Self.allLooks.map(\.look).filter { $0 != first.look }
    #expect(losses.met?.looks == looks)
    #expect(losses.met?.looks.count == 80, "the most that a database can have to remember")
  }

  @Test func aLossThatIsNotedWhileAnotherLookAsksIsNoFileThatCameBack() {
    let losses = LossMet()
    let log = Self.look(lost: [Self.lost(.log)])
    _ = losses.look {
      _ = losses.look { log }
      return Self.look()
    }
    #expect(losses.met?.looks == [log.look])
    _ = losses.look { Self.look() }
    #expect(losses.met?.looks == [log.look, Self.look().look], "the next look finds it back")
  }

  /// The look began while the first loss was remembered: what it did not find says nothing of the one that came after a person's word.
  @Test func aLookThatBeganBeforeTheForgettingSaysNothingOfALossThatCameAfterIt() {
    let losses = LossMet()
    let file = Self.look(lost: [Self.lost(.database)])
    for stale in [Self.look(), Self.look(notAnswered: [.log])] {
      _ = losses.look { file }
      _ = losses.look {
        #expect(
          losses.forget(
            SQLiteLossMet(looks: [file.look]), unlessALossWasNotedSince: losses.lossesNoted)
            == .forgotten)
        _ = losses.look { file }
        return stale
      }
      #expect(losses.met?.looks == [file.look])
      #expect(losses.met?.aCopyCanLackRows == false, "a copy has all rows, and is written")
      #expect(
        losses.forget(
          SQLiteLossMet(looks: [file.look]), unlessALossWasNotedSince: losses.lossesNoted)
          == .forgotten)
    }
  }

  /// One that names a lost file is noted also where it began before the person's word.
  @Test func aLookThatNamesALostFileIsNotedAlsoAfterTheForgetting() {
    let losses = LossMet()
    let (log, cutShort) = (
      Self.look(lost: [Self.lost(.log)]),
      Self.look(lost: [Self.lost(.database)], notAnswered: [.log])
    )
    _ = losses.look { log }
    _ = losses.look {
      #expect(
        losses.forget(
          SQLiteLossMet(looks: [log.look]), unlessALossWasNotedSince: losses.lossesNoted)
          == .forgotten)
      return cutShort
    }
    #expect(losses.met?.looks == [cutShort.look])
  }

  /// Also where that loss is one that is remembered already.
  @Test func aLossThatIsNotedAfterTheCountIsNotForgotten() {
    let losses = LossMet()
    let log = Self.look(lost: [Self.lost(.log)])
    let judged = SQLiteLossMet(looks: [log.look])
    _ = losses.look { log }
    let count = losses.lossesNoted
    _ = losses.look { log }
    #expect(
      losses.forget(judged, unlessALossWasNotedSince: count) == .lossFoundMeanwhile(judged))
    #expect(losses.met == judged)
    #expect(losses.forget(judged, unlessALossWasNotedSince: losses.lossesNoted) == .forgotten)
    #expect(losses.met == nil)
  }

  /// The same loss in a look that was cut short is another look than the one that the person was shown.
  @Test func aLookThatWasCutShortAfterTheShowingIsNotForgotten() {
    let losses = LossMet()
    let log = Self.look(lost: [Self.lost(.log)])
    let shown = SQLiteLossMet(looks: [log.look])
    _ = losses.look { log }
    let cutShort = Self.look(lost: [Self.lost(.log)], notAnswered: [.database])
    _ = losses.look { cutShort }
    let met = SQLiteLossMet(looks: [log.look, cutShort.look])
    #expect(
      losses.forget(shown, unlessALossWasNotedSince: losses.lossesNoted)
        == .lossFoundMeanwhile(met))
    #expect(losses.met == met)
  }

  /// One that names no lost file holds the person's word up as little as one that found every file.
  @Test func aLookWithoutALossThatCameAfterTheShowingHoldsNoForgettingUp() {
    let losses = LossMet()
    let log = Self.look(lost: [Self.lost(.log)])
    let shown = SQLiteLossMet(looks: [log.look])
    _ = losses.look { log }
    let unanswered = Self.look(notAnswered: [.sharedMemory])
    _ = losses.look { unanswered }
    #expect(losses.met?.looks == [log.look, unanswered.look])
    #expect(losses.forget(shown, unlessALossWasNotedSince: losses.lossesNoted) == .forgotten)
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
        let shown = lossMet(afterLooksThatNamed: judged)
        let latch = holds.latch()
        let write = holds.task {
          try await db.readToRescueRowsByTheWriter { _ in try latch.hold() }
        }
        try await latch.waitEntered()
        let forgetting = holds.task { try await db.forgetLossMetOnAPersonsWord(shown) }
        try await until(
          { db.writer.stateNow.callsThatWait == 1 }, awaiting: "the forgetting behind the write")
        #expect(try await isAwayForALook() == judged)
        latch.release()
        try await write.value
        let met = lossMet(afterLooksThatNamed: judged, [])
        #expect(try await forgetting.value == .lossFoundMeanwhile(met))
        #expect(db.lossMet == met)
        #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
        try await db.closeWithEveryFileThere()
      }
    }
  }
}
