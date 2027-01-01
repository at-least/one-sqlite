import CSQLite
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// How often SQLite's question what is at a path is still to fail, and with which errno.
private let failuresToCome = Atomic<Int>(0)
private let reasonOfAFailure = Atomic<Int32>(0)

/// Where the system does not say what is at the path of a file: it may be there as it was, so it is not told as lost. What the same look learned of
/// the other files is noted all the same.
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
  func aLookThatNamesNoLossAndWasNotAnsweredThrowsAndNothingIsRemembered(
    _ kind: SQLiteLostFile.Kind
  )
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
        let close = await db.close()
        guard case .stillOpenAsTheLookFailed = close else {
          Issue.record(
            "db.close() gave \(close) where the look for \(path) was answered by errno \(ESTALE), wanted .stillOpenAsTheLookFailed"
          )
          return
        }
      }
      #expect(db.lossMet == nil)
      #expect(await db.close() == .closed)
    }
  }

  /// A list without the path that was not answered would say of the log that it is not lost, and a copy would be taken for whole. So the look
  /// throws, and the loss is remembered with what the look did not learn.
  @Test(arguments: [
    (SQLiteLostFile.Kind.database, SQLiteLostFile.Kind.log),
    (.sharedMemory, .database), (.log, .sharedMemory),
  ])
  func whereOnePathIsNotAnsweredTheLookThrowsAndTheLossOfAnotherFileIsNoted(
    _ gone: SQLiteLostFile.Kind, _ unanswered: SQLiteLostFile.Kind
  ) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let (path, asked) = try (Self.path(gone, in: folder), Self.path(unanswered, in: folder))
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      let refused = await FileNumbers.notAnswering(theNextLookAt: asked, by: ETIMEDOUT) {
        await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
      }
      let words = refused?.description ?? ""
      #expect(
        words.contains(
          "(errno \(ETIMEDOUT)); what is known to be lost besides: nothing is at `\(path)` any more"
        ),
        "\(words)")
      #expect(words.contains("the system did not say what is at `\(asked)`"), "\(words)")
      let lost = [SQLiteLostFile(gone, path: path, loss: .missing)]
      let cutShort = SQLiteLookForLostFiles(lost: lost, notAnswered: [unanswered])
      #expect(db.lossMet == SQLiteLossMet(looks: [cutShort]))
      #expect(try await db.lostFiles() == lost)
      let whole = SQLiteLookForLostFiles(lost: lost, notAnswered: [])
      let met = SQLiteLossMet(looks: [cutShort, whole])
      #expect(db.lossMet == met)
      #expect(
        met.aCopyCanLackRows,
        "also of the file alone, by the look in which the log was not answered")
      #expect(await db.close() == .stillOpen(lossMet: met))
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func eachPathIsAskedAndNamedAlsoAfterOneThatWasNotAnswered() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let (file, log) = try (Self.path(.database, in: folder), Self.path(.log, in: folder))
      let refused = await FileNumbers.notAnswering(theNextLookAt: file, by: EIO) {
        await FileNumbers.notAnswering(theNextLookAt: log, by: ESTALE) {
          await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
        }
      }
      let words = refused?.description ?? ""
      for (path, reason) in [(file, EIO), (log, ESTALE)] {
        #expect(words.contains("what is at `\(path)`: "), "\(words)")
        #expect(words.contains("(errno \(reason))"), "\(words)")
      }
      #expect(db.lossMet == nil)
      #expect(await db.close() == .closed)
    }
  }

  /// The database's file is moved away, and the one look at that moment gets no answer about the log. Another program writes row 3 into the file and
  /// copies it there out of its log, and the file is put back before the next look: a close that copied the log over it would cost that row.
  @Test func aLossThatALookFoundWhichWasCutShortKeepsTheRowThatAnotherProgramWroteMeanwhile()
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
      try await db.emptyWriteAheadLog()
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
      let path = try Self.path(.database, in: folder)
      let files = FileManager.default
      func copy(_ name: String, of path: String) throws -> String {
        let copy = folder.appending(path: name).path
        try files.copyItem(atPath: path, toPath: copy)
        return copy
      }
      try files.moveItem(atPath: path, toPath: path + ".away")
      _ = try await FileNumbers.notAnswering(theNextLookAt: Self.path(.log, in: folder), by: ESTALE)
      {
        await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
      }
      // as its bytes are in the file once that program has ended
      let written = try copy("written.db", of: path + ".away")
      let other = try SQLiteDatabase(path: written, file: .mustExist)
      try await other.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (3)") }
      try await other.closeWithEveryFileThere()
      let file = try FileHandle(forWritingTo: URL(filePath: path + ".away"))
      try file.write(contentsOf: Data(contentsOf: URL(filePath: written)))
      try file.close()
      try files.moveItem(atPath: path + ".away", toPath: path)

      #expect(try await db.lostFiles() == [])
      let there = files.contents(atPath: path)
      let closed = await db.close()
      #expect(
        closed
          == .stillOpen(
            lossMet: SQLiteLossMet(looks: [
              SQLiteLookForLostFiles(
                lost: [SQLiteLostFile(.database, path: path, loss: .missing)], notAnswered: [.log]),
              SQLiteLookForLostFiles(lost: [], notAnswered: []),
            ])))
      #expect(files.contents(atPath: path) == there)
      #expect(try await rows(ofDatabaseAt: copy("alone.db", of: path)) == [1, 3])
      await db.closeGivingUpLostFiles()
      #expect(files.contents(atPath: path) == there)
    }
  }

  /// Each of what holds a log back does so by a look of its own that was cut short.
  @Test func aLookThatWasCutShortAndNamedALossHoldsTheLogAsAnyLoss() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let (path, log) = try (Self.path(.database, in: folder), Self.path(.log, in: folder))
      let index = try Self.path(.sharedMemory, in: folder)
      try FileManager.default.moveItem(atPath: index, toPath: index + ".away")
      let met = SQLiteLossMet(looks: [
        SQLiteLookForLostFiles(
          lost: [SQLiteLostFile(.sharedMemory, path: index, loss: .missing)], notAnswered: [.log])
      ])
      _ = await FileNumbers.notAnswering(theNextLookAt: log, by: EIO) {
        await #expect(
          throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
        ) {
          try await db.emptyWriteAheadLog()
        }
      }
      #expect(db.lossMet == met)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aLookThatWasCutShortAndNamedNoFileIsNotedAfterALoss() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try Self.path(.database, in: folder)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      let lost = try await db.lostFiles()
      try #require(db.lossMet?.aCopyCanLackRows == false)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
      _ = try await FileNumbers.notAnswering(theNextLookAt: Self.path(.log, in: folder), by: EIO) {
        await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
      }
      let met = SQLiteLossMet(looks: [
        SQLiteLookForLostFiles(lost: lost, notAnswered: []),
        SQLiteLookForLostFiles(lost: [], notAnswered: [.log]),
      ])
      #expect(db.lossMet == met)
      #expect(met.aCopyCanLackRows)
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
      #expect(db.lossMet == lossMet(afterLooksThatNamed: lost))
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

  /// A database on whose file SQLite alone is asked, whether it is at its path: another stood there as the writer had opened its own, so no number
  /// was noted. `body` is given a look by the writer, as a reader opened the file once it was there. `failuresToCome` and `reasonOfAFailure`
  /// say what SQLite is answered. For a process of its own, as SQLite's calls of the system are those of the whole process.
  private static func withAFileThatSQLiteAloneIsAskedOf(
    _ body: (SQLiteDatabase, _ path: String, _ look: () async throws -> [SQLiteLostFile])
      async throws -> Void
  ) async throws {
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
      let look = { try await db.readToRescueRowsByTheWriter { tx in try tx.lostFiles() } }
      let lostAtFirst = try await look()
      try #require(lostAtFirst == [])
      guard let layer = unsafe sqlite3_vfs_find("unix") else {
        Issue.record("SQLite gave no layer of files named unix")
        return
      }
      let answer: @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<stat>) -> Int32 = {
        path, found in
        if failuresToCome.load(ordering: .relaxed) > 0 {
          failuresToCome.subtract(1, ordering: .relaxed)
          errno = reasonOfAFailure.load(ordering: .relaxed)
          return -1
        }
        return unsafe stat(path, found)
      }
      try #require(
        unsafe layer.pointee.xSetSystemCall(
          layer, "stat", unsafeBitCast(answer, to: sqlite3_syscall_ptr.self)) == SQLITE_OK)
      try await body(db, path, look)
    }
  }

  @Test func aFileOfWhichSQLiteIsNotAnsweredIsNotToldAsReplaced() async {
    await #expect(processExitsWith: .success) {
      try await Self.withAFileThatSQLiteAloneIsAskedOf { db, _, look in
        reasonOfAFailure.store(EIO, ordering: .relaxed)
        failuresToCome.store(1, ordering: .relaxed)
        await #expect(throws: SQLiteError.self) { try await look() }
        #expect(failuresToCome.load(ordering: .relaxed) == 0, "SQLite asked")
        #expect(db.lossMet == nil)
        #expect(await db.close() == .closed)
      }
    }
  }

  @Test func aLookInWhichASignalInterruptedSQLitesQuestionAsksAgain() async {
    await #expect(processExitsWith: .success) {
      try await Self.withAFileThatSQLiteAloneIsAskedOf { db, _, look in
        reasonOfAFailure.store(EINTR, ordering: .relaxed)
        failuresToCome.store(2, ordering: .relaxed)
        let lost = try await look()
        #expect(lost == [])
        #expect(failuresToCome.load(ordering: .relaxed) == 0, "SQLite asked, and was asked again")
        #expect(db.lossMet == nil)
        #expect(await db.close() == .closed)
      }
    }
  }

  /// The package's own question comes first, and found the file.
  @Test func aFileThatWentBeforeSQLiteAskedIsMissingAndNotReplaced() async {
    await #expect(processExitsWith: .success) {
      try await Self.withAFileThatSQLiteAloneIsAskedOf { db, path, look in
        for reason in [ENOENT, ENOTDIR, EACCES, EPERM, ELOOP] {
          reasonOfAFailure.store(reason, ordering: .relaxed)
          failuresToCome.store(1, ordering: .relaxed)
          let lost = try await look()
          #expect(
            lost == [SQLiteLostFile(.database, path: path, loss: .missing)], "errno \(reason)")
          #expect(failuresToCome.load(ordering: .relaxed) == 0, "SQLite asked")
        }
        await db.closeGivingUpLostFiles()
      }
    }
  }
}
