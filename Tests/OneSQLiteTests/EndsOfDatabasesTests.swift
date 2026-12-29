import Foundation
import OneSQLiteTesting
import TestSupport
import Testing

@testable import OneSQLite

/// What OneSQLiteTesting's `whyDatabasesStayOpen(at:)` goes by, where a test has to hold the thread of the connection that writes.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct EndsOfDatabasesTests {
  /// Lets a database go whose writer is held by `latch` on its thread, with its log deleted. So its end has begun and is not over.
  private static func letGo(in folder: URL, heldBy latch: Latch, of holds: Holds) async throws {
    let db = try await freshDatabase(folder)
    let writer = db.writer
    holds.task { try await writer.afterTheCalls { _ in Result { try latch.hold() } }?.get() }
    try await latch.waitEntered()
    try FileManager.default.removeItem(atPath: try realPath(folder) + "/test.db-wal")
  }

  /// "None" before it has decided would pass a test that forgot to close its database.
  @Test func oneThatWasLetGoAndHasNotEndedYetIsWaitedFor() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (latch, order) = (holds.latch(), CallOrder())
        try await Self.letGo(in: folder, heldBy: latch, of: holds)
        let path = folder.appending(path: "test.db").path
        let asked = holds.task(executorPreference: order) { await whyDatabasesStayOpen(at: path) }
        // the question was put once that returns, while the writer is held
        await order.allCalled()
        // one of another path is not held up by it
        #expect(await whyDatabasesStayOpen(at: path + ".other") == [])
        latch.release()
        #expect(try await asked.value.count == 1)
      }
    }
  }

  @Test func oneThatIsLetGoWhileTheLookIsNotAnsweredIsNamedWithThat() async throws {
    try await withScratch { folder in
      func letGo() async throws {
        let db = try await freshDatabase(folder)
        _ = await db.writer.afterTheCalls { $0.isTheLookForLostFilesRefused = true }
      }
      try await letGo()
      let path = folder.appending(path: "test.db").path
      let refusal = try errorOfACall(
        .lostFiles, extendedCode: 1802, onDatabaseAt: try realPath(folder) + "/test.db")
      #expect(await whyDatabasesStayOpen(at: path) == [.theLookFailed(refusal)])
    }
  }

  /// A program that opens and closes for as long as it runs keeps no more for it.
  @Test func nothingIsKeptOfADatabaseThatIsOpenOrHasClosed() async throws {
    try await withScratch { folder in
      let path = folder.appending(path: "test.db").path
      let ends = EndsOfDatabases.ofThisProcess
      let db = try await freshDatabase(folder)
      #expect(ends.count(at: path) == 0, "it is open")
      #expect(await db.close() == .closed)
      #expect(ends.count(at: path) == 0, "it has closed")
      let again = try SQLiteDatabase(path: path, file: .mustExist)
      try FileManager.default.removeItem(atPath: try realPath(folder) + "/test.db-wal")
      await again.closeGivingUpLostFiles()
      #expect(ends.count(at: path) == 0, "its files were given up")
    }
  }
}
