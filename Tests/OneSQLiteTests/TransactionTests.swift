import TestSupport
import Testing

@testable import OneSQLite

@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct TransactionTests {
  /// No test can make the checkpoint fail once VACUUM has committed: its words, by values.
  @Test func aCheckpointThatFailsAfterVacuumSaysTheRebuildWasCommitted() {
    let refused = SQLiteError.failed(
      SQLiteFailure(
        code: 1, extendedCode: 1, message: "SQL logic error", sql: "", step: .vacuumCheckpoint,
        busyTimeout: .seconds(1), log: "P-wal"))
    #expect(
      refused.description
        == "SQLite failed (1): SQL logic error, in vacuum()'s copy of the rebuilt file from the log, after the rebuild was committed: a later write copies it"
    )
  }

  /// As where the log was moved or deleted while the database was open: no later write brings the rebuilt file to the path then.
  @Test func aDiskThatFailsInTheCheckpointAfterVacuumLeadsToTheStepsAsAtEveryOtherStep() {
    func words(_ step: SQLiteStep) -> (place: Substring, way: Substring, openAgain: SQLiteOpenAgain)
    {
      let error = SQLiteError.failed(
        SQLiteFailure(
          code: 10, extendedCode: 10, message: "disk I/O error", sql: "", step: step,
          busyTimeout: .seconds(1), log: "P-wal"))
      let parts = error.description.split(separator: "; ", maxSplits: 1)
      return (parts[0], parts.count > 1 ? parts[1] : "", error.openAgain)
    }
    let found = words(.vacuumCheckpoint)
    #expect(
      found.place
        == "SQLite failed (10): disk I/O error, in vacuum()'s copy of the rebuilt file from the log, after the rebuild was committed"
    )
    #expect(found.way.contains("do not end it before a step says so"))
    #expect(found.way == words(.commit).way)
    #expect(found.openAgain == .notBeforeTheSteps)
  }

  @Test func aThrowEndsAReadAndItsConnectionServesTheNext() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder, readers: 1)
      await #expect(throws: CancellationError.self) {
        try await db.read { _ in throw CancellationError() }
      }
      #expect(try await rowCountOfT(in: db) == 0)
    }
  }
}
