import CSQLite
import Dispatch
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// `db.damageMet` where the damage was told to nobody: DamageMetAskedTests has the calls that tell their caller.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct DamageMetAskedAfterABeginTests {
  /// The begin of a write reads the first page, once its caller was told already that it is cancelled.
  @Test func whatABeginMetWhoseCallerHadGoneIsTold() async throws {
    try await withScratch { folder in
      try requireVFSByFileName()
      let path = folder.appending(path: VFSByFileName.actedOnOnceATransactionHasTheLog).path
      let db = try SQLiteDatabase(
        path: path, file: .mustBeNew, readers: 1, busyTimeout: longerThanPatience)
      // by another connection, so that none of the database has the first page as it is now
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE,
        running: "CREATE TABLE \"t\" (\"x\" INTEGER) STRICT; PRAGMA wal_checkpoint(TRUNCATE)")
      defer { unsafe sqlite3_close_v2(other) }
      // closed once the database is, as a close drops the locks of this process on the file
      let file = unsafe open(path, O_WRONLY)
      defer { close(file) }
      let hasEnded = DispatchSemaphore(value: 0)
      let underWay = Mutex<Task<Void, any Error>?>(nil)
      VFSByFileName.once(in: folder) {
        guard let call = underWay.withLock({ $0 }) else { return SQLITE_IOERR }
        call.cancel()
        guard hasEnded.wait(timeout: .now() + patience) == .success else { return SQLITE_IOERR }
        // the number of pages in the header, far more than there are
        return unsafe pwrite(file, [0, 255, 255, 255] as [UInt8], 4, 28) == 4
          ? SQLITE_OK : SQLITE_IOERR
      }
      let (mayBegin, begin) = AsyncStream.makeStream(of: Void.self)
      let call = Task {
        defer { hasEnded.signal() }
        for await _ in mayBegin { break }
        try await db.write { _ in }
      }
      underWay.withLock { $0 = call }
      begin.yield()
      await #expect(throws: CancellationError.self) { try await call.value }
      // the next call on that connection has its turn once the begin has ended
      _ = await db.writer.afterTheCalls { _ in }
      guard case .failed(let failure)? = db.damageMet else {
        Issue.record(
          "db.damageMet gave \(String(describing: db.damageMet)), wanted .failed of a damaged file, with the extendedCode 11: look at what DamageMet.note(_:) was told"
        )
        return
      }
      #expect(failure.extendedCode == 11)
      await db.closeGivingUpLostFiles()
    }
  }
}
