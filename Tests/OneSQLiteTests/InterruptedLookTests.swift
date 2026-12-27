import CSQLite
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// How often the system's answer about an open file is still to be the one that a test gave, and which that is.
private let answersToCome = Atomic<Int>(0)
private let reasonToGive = Atomic<Int32>(0)

/// Where the system does not say how long the database's file is.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct InterruptedLookTests {
  /// In a process of its own, as SQLite's calls of the system are those of the whole process.
  @Test func aLookThatASignalInterruptedAsksAgainAndOneThatFailedDoesNot() async {
    await #expect(processExitsWith: .success) {
      try await withScratch { folder in
        let db = try await freshDatabase(folder)
        guard let layer = unsafe sqlite3_vfs_find(nil) else {
          Issue.record("SQLite gave no layer of files of its own, want its default")
          return
        }
        let answer: @convention(c) (Int32, UnsafeMutablePointer<stat>?) -> Int32 = { file, found in
          if answersToCome.load(ordering: .relaxed) > 0 {
            answersToCome.subtract(1, ordering: .relaxed)
            errno = reasonToGive.load(ordering: .relaxed)
            return -1
          }
          return unsafe fstat(file, found!)
        }
        let isSet = unsafe layer.pointee.xSetSystemCall(
          layer, "fstat", unsafeBitCast(answer, to: sqlite3_syscall_ptr.self))
        try #require(isSet == SQLITE_OK)

        reasonToGive.store(EINTR, ordering: .relaxed)
        answersToCome.store(3, ordering: .relaxed)
        #expect(try await db.lostFiles() == [])
        #expect(answersToCome.load(ordering: .relaxed) == 0, "each of the three was asked again")

        reasonToGive.store(EIO, ordering: .relaxed)
        answersToCome.store(2, ordering: .relaxed)
        let refused = try await #require(throws: SQLiteError.self) { try await db.lostFiles() }
        #expect("\(refused)".contains("1802"), "it says: \(refused)")
        #expect(answersToCome.load(ordering: .relaxed) == 1, "asked once, as EIO stands")
        answersToCome.store(0, ordering: .relaxed)

        reasonToGive.store(EINTR, ordering: .relaxed)
        answersToCome.store(1, ordering: .relaxed)
        #expect(await db.close() == .closed)
      }
    }
  }
}
