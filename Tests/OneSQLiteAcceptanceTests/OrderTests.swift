import Dispatch
import Foundation
import OneSQLite
import TestSupport
import Testing

extension TransactionTests {
  @Test func writesRunInTheOrderCalled() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let holder = try await holds.write(of: db)
        let order = CallOrder()
        let ran = Events()
        let calls = (1...6).map { n in
          holds.task(executorPreference: order) {
            try await db.write { tx in
              ran.add("\(n)")
              try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(n))")
            }
          }
        }
        await order.allCalled()
        try await holder.end()
        for call in calls { try await call.value }
        #expect(
          ran.list == ["1", "2", "3", "4", "5", "6"],
          "six writes called in turn behind a write under way ran in the order \(ran.list)")
      }
    }
  }

  @Test func aReadCalledBeforeCloseRunsThoughItStillWaitedItsTurn() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
        let holders = try await holds.reads(db.readerCount, of: db)
        let order = CallOrder()
        let ended = DispatchSemaphore(value: 0)
        let waiting = holds.task(executorPreference: order) {
          defer { ended.signal() }
          return try await db.read { tx in try tx.rows("SELECT \"x\" FROM \"t\"").count }
        }
        await order.allCalled()
        let closing = holds.task { try await db.closeWithEveryFileThere() }
        // a write, not a read: a read waits for the held readers
        try await untilCloseBegan(refusing: { try await db.write { _ in } })
        try await holders.end()
        try await waitOffPool(
          for: ended,
          awaiting: "the end of the db.read called before close(), whose readers are released")
        #expect(try await waiting.value == 1, "the rows the read called before close() found")
        try await closing.value
      }
    }
  }

  @Test func aCallerCancelledWhileItsWriteWaitsItsTurnNeverRunsTheBody() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let holder = try await holds.write(of: db)
        let order = CallOrder()
        let ran = Counter()
        let ended = DispatchSemaphore(value: 0)
        let waiting = holds.task(executorPreference: order) {
          defer { ended.signal() }
          try await db.write { tx in
            ran.add()
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
          }
        }
        await order.allCalled()
        waiting.cancel()
        // the caller is told at once, while the write before it is still under way
        try await waitOffPool(
          for: ended, awaiting: "the end of the db.write cancelled while it waited its turn")
        await #expect(throws: CancellationError.self) { try await waiting.value }
        try await holder.end()
        #expect(try await rowCountOfT(in: db) == 0)
        #expect(ran.now == 0, "the cancelled write's body ran \(ran.now) times, want 0")
      }
    }
  }

  @Test func aCallerCancelledBeforeItsReadStartsNeverRunsTheBody() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let holders = try await holds.reads(db.readerCount, of: db)
        let order = CallOrder()
        let ran = Counter()
        let ended = DispatchSemaphore(value: 0)
        let waiting = holds.task(executorPreference: order) {
          defer { ended.signal() }
          return try await db.read { tx in
            ran.add()
            return try tx.rows("SELECT \"x\" FROM \"t\"").count
          }
        }
        await order.allCalled()
        waiting.cancel()
        // the caller is told at once, while every reader is still held
        try await waitOffPool(
          for: ended, awaiting: "the end of the db.read cancelled while it waited for a reader")
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
        try await holders.end()
        // a read after them: had the cancelled one stayed queued, it ran before this one
        #expect(try await rowCountOfT(in: db) == 0)
        #expect(ran.now == 0, "the cancelled read's body ran \(ran.now) times, want 0")
      }
    }
  }

  /// That a further one waits, `aReadThatWaitsItsWholeLimitForAReaderIsToldWhileTheReadersAreHeld` holds.
  @Test func asManyReadsRunSideBySideAsTheDatabaseSaysWhichIsFour() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        #expect(db.readerCount == 4)
        let inside = Counter()
        let held = (0..<db.readerCount).map { _ in holds.latch() }
        let reads = held.map { latch in
          holds.task {
            try await db.read { _ in
              inside.add()
              try latch.hold()
            }
          }
        }
        for latch in held { try await latch.waitEntered() }
        #expect(
          inside.now == db.readerCount,
          "\(inside.now) reads were inside their bodies at once, want \(db.readerCount)")
        for latch in held { latch.release() }
        for read in reads { try await read.value }
      }
    }
  }

  @Test func theWaitOfAnOpenThatNamesNoneReadsTenSeconds() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      #expect(db.busyTimeout == .seconds(10))
      try await db.closeWithEveryFileThere()
    }
  }

  /// That it pauses for none of one of zero or less, `BusyWaitTests` holds: here that the wait is the one the open was given.
  @Test(arguments: [Duration.zero, .seconds(-1), .milliseconds(50)])
  func theWaitAnOpenWasGivenIsReadFromTheDatabaseAndNamedByItsRefusal(_ busyTimeout: Duration)
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let holding = try await freshDatabase(folder)
        let waiting = try SQLiteDatabase(
          path: folder.appending(path: "test.db").path, file: .mustExist, busyTimeout: busyTimeout)
        #expect(waiting.busyTimeout == busyTimeout)
        let pragma: SQL = "PRAGMA busy_timeout"
        let ofAReader: Int = try await waiting.read { tx in try tx.oneValue(pragma) }
        let ofTheWriter: Int = try await waiting.write { tx in try tx.oneValue(pragma) }
        #expect(ofAReader == 0, "the documentation of busyTimeout says that the PRAGMA reads 0")
        #expect(ofTheWriter == 0, "the documentation of busyTimeout says that the PRAGMA reads 0")
        let holder = try await holds.write(of: holding)
        let refused = await #expect(throws: SQLiteError.self) {
          try await waiting.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
        }
        try await holder.end()
        guard case .busy(let failure) = refused else {
          Issue.record(
            "db.write, called while another connection's write was held, threw \(refused.map { "\($0)" } ?? "no SQLiteError"), want SQLiteError.busy"
          )
          return
        }
        #expect(failure.busyTimeout == busyTimeout)
        #expect(failure.code == 5, "the primary code is \(failure.code), want 5 (SQLITE_BUSY)")
        #expect(failure.step == .beginWrite, "the step is \(failure.step), want beginWrite")
        let words = refused?.description ?? ""
        #expect(
          words
            == "the write could not start (5): database is locked; another connection, of this process or another, held this file's write lock for the whole wait of \(busyTimeout): call again, or end that connection's transaction",
          "a write that waited out the lock says: \(words)")
        #expect(try await rowCountOfT(in: waiting) == 0, "the busy write's row is there")
        try await waiting.closeWithEveryFileThere()
        try await holding.closeWithEveryFileThere()
      }
    }
  }

  /// The words name the wait of the open, so one that ignored its `busyTimeout` fails here.
  @Test func aVacuumThatWaitedItsBusyTimeoutForAnotherConnectionsLockSaysItWasBusyInVacuum()
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let holding = try await freshDatabase(folder)
        let waiting = try SQLiteDatabase(
          path: folder.appending(path: "test.db").path, file: .madeIfMissing,
          busyTimeout: .milliseconds(50))
        let held = holds.latch()
        let holder = holds.task {
          try await holding.write { tx in
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
            try held.hold()
          }
        }
        try await held.waitEntered()
        let refused = await #expect(throws: SQLiteError.self) { try await waiting.vacuum() }
        held.release()
        try await holder.value
        let words = refused?.description ?? ""
        #expect(
          words
            == "SQLite is busy (5): database is locked, in vacuum(); another connection held the lock for the whole wait of 0.05 seconds: call again, or end that connection's transaction",
          "a vacuum that waited out the lock says: \(words)")
        try await waiting.closeWithEveryFileThere()
        try await holding.closeWithEveryFileThere()
      }
    }
  }

  @Test func aWriteCalledWhileCloseWaitsForAReadIsRefused() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let read = try await holds.reads(1, of: db)
        let closing = holds.task { try await db.closeWithEveryFileThere() }
        try await untilCloseBegan(refusing: {
          _ = try await db.read { tx in try tx.rows("SELECT 1 AS \"x\"") }
        })
        await #expect(throws: SQLiteError.closed) {
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
        }
        await #expect(throws: SQLiteError.closed) { try await db.vacuum() }
        try await read.end()
        try await closing.value
        let reopened = try SQLiteDatabase(
          path: folder.appending(path: "test.db").path, file: .madeIfMissing)
        #expect(
          try await rowCountOfT(in: reopened) == 0,
          "t has rows after the write refused while close() waited, want none of it written")
        try await reopened.closeWithEveryFileThere()
      }
    }
  }
}
