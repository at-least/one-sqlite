import Dispatch
import Foundation
import OneSQLite
import TestSupport
import Testing

/// TestSupport's `withHolds`, `withReadersHeld` and `onEveryReader`, by which a test has calls hold readers and the writer
/// of a database.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct HeldReadersTests {
  private struct EndedEarly: Error {}

  /// Held on, they would keep the database's files open in a folder that is deleted, and each its thread until `patience` is over.
  /// A hold that nothing releases ends only there, so the time says whether each was released.
  @Test func readersAreLetGoWhereTheTestThatHoldsThemThrows() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let began = ContinuousClock.now
      await #expect(throws: EndedEarly.self) {
        try await withReadersHeld(db.readerCount, of: db) { throw EndedEarly() }
      }
      let passed = ContinuousClock.now - began
      #expect(passed < .seconds(patienceInSeconds), "a reader was held for \(passed)")
      let counts = try await onEveryReader(of: db) { tx, _ in
        try tx.oneValue("SELECT count(*) FROM \"t\"") as Int
      }
      #expect(counts == Array(repeating: 0, count: db.readerCount))
      try await db.closeWithEveryFileThere()
    }
  }

  /// The write that waits behind the held one is cancelled before the latch lets the held one go, and so never runs.
  @Test func eachHeldCallAndTaskHasEndedWhereTheTestThatHoldsThemThrows() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let order = CallOrder()
      let events = Events()
      await #expect(throws: EndedEarly.self) {
        try await withHolds { holds in
          _ = try await holds.write(of: db) { tx in
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
          }
          holds.task(executorPreference: order) {
            defer { events.add("the call behind ended") }
            try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
          }
          await order.allCalled()
          throw EndedEarly()
        }
      }
      #expect(events.list == ["the call behind ended"])
      #expect(try await rowCountOfT(in: db) == 1, "the rows of the held write alone")
      try await db.closeWithEveryFileThere()
    }
  }

  /// Not only after `patience`, by a wait for a latch that no call comes to hold any more.
  @Test func aReadThatIsNeverHeldIsToldByItsOwnErrorAtOnce() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.closeWithEveryFileThere()
      let began = ContinuousClock.now
      await #expect(throws: SQLiteError.closed) {
        _ = try await onEveryReader(of: db) { _, _ in 0 }
      }
      await #expect(throws: SQLiteError.closed) {
        try await withReadersHeld(1, of: db) {}
      }
      #expect(ContinuousClock.now - began < .seconds(patienceInSeconds))
    }
  }

  /// The other readers' bodies end a moment after the first has thrown, unless the test says before that the call has
  /// returned: one that did not wait for them returns first.
  @Test func onEveryReaderReturnsOnceEachReadHasEndedAlsoWhereOneThrew() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let returned = DispatchSemaphore(value: 0)
      let ended = Counter()
      await #expect(throws: EndedEarly.self) {
        _ = try await onEveryReader(of: db) { _, reader in
          if reader == 1 { throw EndedEarly() }
          _ = returned.wait(timeout: .now() + .milliseconds(500))
          ended.add()
        }
      }
      #expect(ended.now == db.readerCount - 1)
      for _ in 1..<db.readerCount { returned.signal() }
      try await db.closeWithEveryFileThere()
    }
  }

  @Test func aPathThatLeadsNowhereIsToldWithTheCallSiteAndTheFix() async throws {
    try await withScratch { folder in
      let refused = #expect(throws: TestSupportFailure.self) {
        _ = try logPath(besideFileAt: folder.appending(path: "none").path)
      }
      let words = refused?.description ?? ""
      #expect(
        words.contains("called at OneSQLiteAcceptanceTests/HeldReadersTests.swift:"), "\(words)")
      #expect(
        words.contains("errno \(ENOENT), \(unsafe String(cString: strerror(ENOENT)))"), "\(words)")
      #expect(words.contains("make it before this call"), "\(words)")
    }
  }
}
