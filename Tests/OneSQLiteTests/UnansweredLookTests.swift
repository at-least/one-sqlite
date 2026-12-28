import CSQLite
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// How often SQLite's question what is at a path is still to fail with EIO.
private let failuresToCome = Atomic<Int>(0)

/// Where the system does not say what is at the path of a file: it may be there as it was, so nothing is told as lost, and nothing is
/// remembered.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct UnansweredLookTests {
  private static func path(_ kind: SQLiteLostFile.Kind, in folder: URL) throws -> String {
    let end =
      switch kind {
      case .database: ""
      case .log: "-wal"
      case .sharedMemory: "-shm"
      }
    return try realPath(folder) + "/test.db" + end
  }

  @Test(arguments: SQLiteLostFile.Kind.allCases)
  func aLookThatTheSystemDidNotAnswerThrowsAndNoLossIsRemembered(_ kind: SQLiteLostFile.Kind)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try Self.path(kind, in: folder)
      let refused = await FileNumbers.notAnswering(theNextLookAt: path, by: EIO) {
        await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
      }
      let words = refused?.description ?? ""
      #expect(words.contains("(1802): the system did not say what is at `\(path)`: "), "\(words)")
      #expect(words.contains("(errno \(EIO))"), "the system's number: \(words)")
      #expect(db.lossMet == nil)
      #expect(try await db.lostFiles() == [])
      #expect(await db.close() == .closed)
    }
  }

  @Test(arguments: SQLiteLostFile.Kind.allCases)
  func aCloseWhoseLookTheSystemDidNotAnswerSaysSoAndTheNextOneCloses(_ kind: SQLiteLostFile.Kind)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try Self.path(kind, in: folder)
      await FileNumbers.notAnswering(theNextLookAt: path, by: ESTALE) {
        guard case .stillOpenAsTheLookFailed = await db.close() else {
          Issue.record("the close did not say that its look failed")
          return
        }
      }
      #expect(db.lossMet == nil)
      #expect(await db.close() == .closed)
    }
  }

  /// A list without the path that was not answered would say of the log that it is not lost, and a copy would be taken for whole.
  @Test(arguments: [
    (SQLiteLostFile.Kind.database, SQLiteLostFile.Kind.log),
    (.sharedMemory, .database), (.log, .sharedMemory),
  ])
  func whereOnePathIsNotAnsweredTheLookThrowsAlsoWhereAnotherFileIsGone(
    _ gone: SQLiteLostFile.Kind, _ unanswered: SQLiteLostFile.Kind
  ) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let (path, asked) = try (Self.path(gone, in: folder), Self.path(unanswered, in: folder))
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      await FileNumbers.notAnswering(theNextLookAt: asked, by: ETIMEDOUT) {
        _ = await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
      }
      #expect(db.lossMet == nil)
      let lost = [SQLiteLostFile(gone, path: path, loss: .missing)]
      #expect(try await db.lostFiles() == lost)
      #expect(db.lossMet?.answers == [lost])
      await db.closeGivingUpLostFiles()
    }
  }

  /// Nothing is there, or this process may not learn it, and that stays so: a folder that it may not search can be one that somebody put in
  /// the right one's place.
  @Test(arguments: [ENOENT, ENOTDIR, EACCES, EPERM, ELOOP])
  func aFileThatTheSystemSaysIsNotToBeReachedIsMissing(_ reason: Int32) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try Self.path(.log, in: folder)
      let lost = try await FileNumbers.notAnswering(theNextLookAt: path, by: reason) {
        try await db.lostFiles()
      }
      #expect(lost == [SQLiteLostFile(.log, path: path, loss: .missing)])
      #expect(db.lossMet?.answers == [lost])
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aLookThatASignalInterruptedAsksAgain() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try Self.path(.log, in: folder)
      let lost = try await FileNumbers.notAnswering(theNextLookAt: path, by: EINTR) {
        try await db.lostFiles()
      }
      #expect(lost == [])
      #expect(await db.close() == .closed)
    }
  }

  /// The one question that SQLite asks for a look: whether the file is at its path, where another stood there as the writer had opened its
  /// own. In a process of its own, as SQLite's calls of the system are those of the whole process.
  @Test func aFileOfWhichSQLiteIsNotAnsweredIsNotToldAsReplaced() async {
    await #expect(processExitsWith: .success) {
      try await withScratch { folder in
        try requireVFSByFileName()
        let other = try await killedDatabase("other.db", holding: 2, in: folder)
        let path = try await killedDatabase(
          VFSByFileName.actedOnOnceOpenedAndAtEachPragma, holding: 1, in: folder)
        let away = folder.appending(path: "away.db").path
        let acts = Counter()
        VFSByFileName.once(in: folder) {
          acts.add()
          let isDone =
            switch acts.now {
            case 1: unsafe rename(path, away) == 0 && rename(other, path) == 0
            // the writer's first PRAGMA, by which SQLite opens the log
            case 2: unsafe rename(path, other) == 0 && rename(away, path) == 0
            default: true
            }
          return isDone ? SQLITE_OK : SQLITE_IOERR
        }
        let db = try SQLiteDatabase(path: path, file: .mustExist)
        // by the writer, which alone is asked to look in a write: a reader opened the file once it was there
        #expect(try await db.write { tx in try tx.lostFiles() } == [])
        guard let layer = unsafe sqlite3_vfs_find("unix") else {
          Issue.record("SQLite gave no layer of files named unix")
          return
        }
        let answer: @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<stat>) -> Int32 = {
          path, found in
          if failuresToCome.load(ordering: .relaxed) > 0 {
            failuresToCome.subtract(1, ordering: .relaxed)
            errno = EIO
            return -1
          }
          return unsafe stat(path, found)
        }
        try #require(
          unsafe layer.pointee.xSetSystemCall(
            layer, "stat", unsafeBitCast(answer, to: sqlite3_syscall_ptr.self)) == SQLITE_OK)
        failuresToCome.store(1, ordering: .relaxed)
        await #expect(throws: SQLiteError.self) {
          try await db.write { tx in try tx.lostFiles() }
        }
        #expect(failuresToCome.load(ordering: .relaxed) == 0, "SQLite asked")
        #expect(db.lossMet == nil)
        #expect(await db.close() == .closed)
      }
    }
  }
}
