import CSQLite
import Foundation
import OneSQLiteTesting
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// A file that was cut or written over in its place is no lost file to `db.lostFiles()`: only a call that reads it meets the damage. The log
/// beside it can be the last place where rows are, so once a call has met damage the database neither copies it nor cuts it.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct DamageMetTests {
  private static let count: SQL = "SELECT sum(length(\"body\")) FROM \"n\""

  /// 300 rows in the file, on many pages, and one more in the log alone. No connection has read a page of a row, but the writer.
  private static func database(
    _ folder: URL, busyTimeout: Duration = longerThanPatience
  ) async throws -> (SQLiteDatabase, path: String) {
    let db = try SQLiteDatabase(
      path: folder.appending(path: "test.db").path, file: .mustBeNew, busyTimeout: busyTimeout)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      for _ in 0..<300 {
        try tx.execute(
          "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
      }
    }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('last')") }
    return (db, try realPath(folder) + "/test.db")
  }

  private static func atThePath(_ path: String) -> [Data?] {
    ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
  }

  /// By its last ten pages, which leaves it bytes: `db.lostFiles()` says nothing of it. Of a file that is much shorter than the database SQLite
  /// itself refuses to copy the log into it.
  private static func cut(_ path: String) throws {
    var found = stat()
    try #require(unsafe stat(path, &found) == 0)
    try #require(unsafe truncate(path, found.st_size - 10 * 4096) == 0)
  }

  /// Its failure is one of a damaged file, by the values that a program goes by and by the words.
  private static func isOfADamagedFile(_ error: (any Error)?, at step: SQLiteStep) -> Bool {
    guard case .failed(let failure) = error as? SQLiteError else { return false }
    return failure.step == step && failure.isOfDamagedFiles && failure.extendedCode != 267
      && error.map { "\($0)" }?.contains("met a damaged file") == true
      && (error as? SQLiteError)?.openAgain == .notBeforeTheSteps
      && (error as? SQLiteError)?.addressOfTheSteps
        == "https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database"
  }

  private static func readMeetsTheDamage(of db: SQLiteDatabase) async throws {
    do {
      try await db.read { tx in _ = try tx.oneValue(count) as Int64 }
    } catch SQLiteError.failed(let failure) where failure.isOfDamagedFiles {
      return
    }
    throw TestSupportFailure("the read of a cut file threw no error of a damaged one")
  }

  private static func isEmptied(_ db: SQLiteDatabase) async -> (any Error)? {
    do {
      try await db.emptyWriteAheadLog()
      return nil
    } catch { return error }
  }

  @Test func aReadUnderWayThatFailsAfterTheEmptyingWasCalledKeepsTheLogOutOfTheFile() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let reading = holds.latch()
        let read = holds.task {
          try await db.read { tx in
            try reading.hold()
            _ = try tx.oneValue(Self.count) as Int64
          }
        }
        try await reading.waitEntered()
        try Self.cut(path)
        let there = Self.atThePath(path)
        let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
        reading.release()
        await #expect(throws: SQLiteError.self) { try await read.value }
        let refused = await #expect(throws: SQLiteError.self) { try await emptying.value }
        #expect(
          Self.isOfADamagedFile(refused, at: .emptyWriteAheadLog), "\(String(describing: refused))")
        #expect(Self.atThePath(path) == there)
        #expect(try await db.lostFiles() == [], "nothing else tells of it")
        await db.closeGivingUpLostFiles()
        #expect(Self.atThePath(path) == there)
      }
    }
  }

  @Test func aReadThatFailsWhileTheEmptyingWaitsForItsTurnKeepsTheLogOutOfTheFile() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let written = try await holds.theWriter(of: db)
        let refused = holds.task { await Self.isEmptied(db) }
        try await until(
          { db.writer.stateNow.callsThatWait == 1 },
          awaiting: "emptyWriteAheadLog() to wait behind the write")
        try Self.cut(path)
        let there = Self.atThePath(path)
        try await Self.readMeetsTheDamage(of: db)
        try await written.end()
        #expect(Self.isOfADamagedFile(try await refused.value, at: .emptyWriteAheadLog))
        #expect(Self.atThePath(path) == there)
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// SQLite waits for the write lock, and the wait of the call would last longer than the test: the mark ends it, and the other connection
  /// holds its lock still.
  @Test func aReadThatFailsWhileSQLiteWaitsForAnotherConnectionsLockEndsTheWait() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "BEGIN IMMEDIATE")
      defer { unsafe sqlite3_close_v2(other) }
      let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
      try Self.cut(path)
      let there = Self.atThePath(path)
      try await Self.readMeetsTheDamage(of: db)
      let refused = await #expect(throws: SQLiteError.self) { try await emptying.value }
      #expect(
        Self.isOfADamagedFile(refused, at: .emptyWriteAheadLog), "\(String(describing: refused))")
      #expect(Self.atThePath(path) == there)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The other connection reads what is newest, so SQLite copies the log at once and waits for that read alone before it cuts the log.
  @Test func aReadThatFailsOnceTheLogIsCopiedKeepsItFromBeingCut() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "BEGIN; SELECT count(*) FROM \"n\"")
      defer { unsafe sqlite3_close_v2(other) }
      let log = Self.atThePath(path)[1]
      let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
      try Self.cut(path)
      try await Self.readMeetsTheDamage(of: db)
      let refused = await #expect(throws: SQLiteError.self) { try await emptying.value }
      #expect(
        Self.isOfADamagedFile(refused, at: .emptyWriteAheadLog), "\(String(describing: refused))")
      #expect(
        refused?.description.contains("the log may have been copied into the file before that")
          == true)
      #expect(Self.atThePath(path)[1] == log)
      await db.closeGivingUpLostFiles()
      #expect(Self.atThePath(path)[1] == log)
    }
  }

  @Test func aFileThatIsLostWhileSQLiteWaitsForAnotherConnectionsLockEndsTheWait() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "BEGIN IMMEDIATE")
      defer { unsafe sqlite3_close_v2(other) }
      let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
      try #require(unsafe truncate(path, 0) == 0)
      let there = Self.atThePath(path)
      await #expect(
        throws: SQLiteError.filesAreLost(
          lossMet(afterLooksThatNamed: [SQLiteLostFile(.database, path: path, loss: .emptied)]),
          step: .emptyWriteAheadLog, log: path + "-wal")
      ) { try await emptying.value }
      #expect(Self.atThePath(path) == there)
      await db.closeGivingUpLostFiles()
    }
  }

  enum Lost: CaseIterable { case theFileIsEmptied, theLogIsDeleted }

  /// As where a read meets damage then. What the log holds can be nowhere else, as in the emptied file, so a write that is committed still keeps it.
  @Test(arguments: Lost.allCases)
  func aFileThatIsLostOnceTheLogIsCopiedKeepsItFromBeingCutAndFromBeginningAnew(_ lost: Lost)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "BEGIN; SELECT count(*) FROM \"n\"")
      let there = Self.atThePath(path)
      let log = try #require(there[1])
      // by another name of the log, which stays once its own is gone
      try FileManager.default.linkItem(atPath: path + "-wal", toPath: path + "-kept")
      func itsLog() throws -> Data {
        try #require(FileManager.default.contents(atPath: path + "-kept"))
      }
      let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
      #expect(Self.atThePath(path)[0] != there[0], "pages of the log are in the file")
      let found: SQLiteLostFile
      switch lost {
      case .theFileIsEmptied:
        try #require(unsafe truncate(path, 0) == 0)
        found = SQLiteLostFile(.database, path: path, loss: .emptied)
      case .theLogIsDeleted:
        try FileManager.default.removeItem(atPath: path + "-wal")
        found = SQLiteLostFile(.log, path: path + "-wal", loss: .missing)
      }
      let met = lossMet(afterLooksThatNamed: [found])
      await #expect(
        throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
      ) {
        try await emptying.value
      }
      #expect(try itsLog() == log)
      unsafe sqlite3_close_v2(other)
      try await db.writePastTheRefusal { tx in
        try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('later')")
      }
      let after = try itsLog()
      #expect(after.count > log.count)
      #expect(after.prefix(log.count) == log)
      await db.closeGivingUpLostFiles()
    }
  }

  enum Unseen: CaseIterable { case theirFolderIsShut, theSystemDoesNotAnswer }

  /// Nothing is lost here, and the database cannot know it. Its writes are committed here all the while. What was told as lost is remembered once the
  /// files are found, until a person's word takes it back, and a look that failed is not.
  @Test(arguments: Unseen.allCases)
  func theLogGrowsWhileItsFilesCannotBeSeenAndBeginsAnewOnceNoLossIsRemembered(_ unseen: Unseen)
    async throws
  {
    try await withScratch { folder in
      guard
        unseen != .theirFolderIsShut
          || permissionsBind(orSayNotHeld: "the log of a database whose folder may not be searched")
      else { return }
      let home = folder.appending(path: "home")
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
      let (db, path) = try await Self.database(home)
      let copying = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "SELECT count(*) FROM \"n\"")
      defer { unsafe sqlite3_close_v2(copying) }
      // open all the while, as no path leads to it from a shut folder
      let file = try FileHandle(forReadingFrom: URL(filePath: path + "-wal"))
      defer { try? file.close() }
      /// The log, all of it in the file of the database by then.
      func logOnceItIsCopied() throws -> Data {
        try #require(
          unsafe sqlite3_exec(copying, "PRAGMA wal_checkpoint(PASSIVE)", nil, nil, nil) == SQLITE_OK
        )
        return try logNow()
      }
      func logNow() throws -> Data {
        try file.seek(toOffset: 0)
        return try #require(try file.readToEnd())
      }
      func writes(_ word: String) async throws {
        try await db.writePastTheRefusal { tx in
          try tx.execute("INSERT INTO \"n\" (\"body\") VALUES (\(word))")
        }
      }
      func theLogGrowsTwice() async throws {
        for word in ["first", "second"] {
          let before = try logOnceItIsCopied()
          try await writes(word)
          let after = try logNow()
          #expect(after.count > before.count)
          #expect(after.prefix(before.count) == before)
        }
      }
      switch unseen {
      case .theirFolderIsShut:
        try #require(unsafe chmod(home.path, 0) == 0)
        do {
          // withScratch cannot delete it shut
          defer { #expect(unsafe chmod(home.path, 0o700) == 0) }
          try await theLogGrowsTwice()
        }
        #expect(try await db.lostFiles() == [])
        try await theLogGrowsTwice()
        try await refusingTheLookForLostFiles(on: db) { try await theLogGrowsTwice() }
        #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
      case .theSystemDoesNotAnswer:
        try await refusingTheLookForLostFiles(on: db) { try await theLogGrowsTwice() }
      }
      #expect(try await db.lostFiles() == [])
      #expect(db.lossMet == nil)
      let before = try logOnceItIsCopied()
      try await writes("third")
      let after = try logNow()
      #expect(after.count == before.count, "it is written over from its start, and not cut")
      #expect(after.prefix(32) != before.prefix(32), "the header of a log that began anew")
      let words: [String] = try await db.read { tx in
        try tx.values("SELECT \"body\" FROM \"n\" ORDER BY \"id\" DESC LIMIT 4")
      }
      #expect(words.prefix(3) == ["third", "second", "first"])
      try await db.closeWithEveryFileThere()
    }
  }

  @Test func readsUnderWayOfWhichNoneFailsAreWaitedForAndTheLogIsEmptied() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let readings = (0..<db.readerCount).map { _ in holds.latch() }
        let reads = readings.map { reading in
          holds.task {
            try await db.read { tx in
              try reading.hold()
              return try tx.oneValue(Self.count) as Int64
            }
          }
        }
        for reading in readings { try await reading.waitEntered() }
        let there = Self.atThePath(path)
        let emptying = try await callWaitingForALock { try await db.emptyWriteAheadLog() }
        #expect(Self.atThePath(path) == there, "nothing is copied before the reads have ended")
        for reading in readings { reading.release() }
        for read in reads { #expect(try await read.value == 270_004) }
        try await emptying.value
        #expect(Self.atThePath(path)[1] == Data())
        try await db.closeWithEveryFileThere()
      }
    }
  }

  @Test func aReadUnderWayThatFailsAfterACloseWasCalledKeepsTheDatabaseOpen() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let reading = holds.latch()
        let read = holds.task {
          try await db.read { tx in
            try reading.hold()
            _ = try tx.oneValue(Self.count) as Int64
          }
        }
        try await reading.waitEntered()
        try Self.cut(path)
        let there = Self.atThePath(path)
        let met = holds.task { await db.close() }
        try await untilCloseBegan(refusing: { try await db.read { _ in } })
        reading.release()
        await #expect(throws: SQLiteError.self) { try await read.value }
        for answer in [try await met.value, await db.close()] {
          guard case .stillOpenAsAFileIsDamaged(let error) = answer else {
            Issue.record("db.close() answered \(answer), wanted .stillOpenAsAFileIsDamaged")
            continue
          }
          #expect(Self.isOfADamagedFile(error, at: .close), "\(error)")
        }
        #expect(Self.atThePath(path) == there)
        #expect(try await db.readToRescueRows { tx in try tx.oneValue("SELECT 1") as Int64 } == 1)
        await db.closeGivingUpLostFiles()
        #expect(Self.atThePath(path) == there)
        #expect(try openPaths().count { $0.contains(folder.lastPathComponent) } == 0)
      }
    }
  }

  @Test func aWriteThatMetDamageKeepsTheDatabaseOpenToo() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await db.closeWithEveryFileThere()
      let anew = try SQLiteDatabase(path: path, file: .mustExist)
      try Self.cut(path)
      let there = Self.atThePath(path)
      await #expect(throws: SQLiteError.self) {
        try await anew.write { tx in try tx.execute("UPDATE \"n\" SET \"body\" = 'x'") }
      }
      try await anew.closeThatAFileFoundDamagedHoldsUp()
      #expect(Self.atThePath(path)[0] == there[0])
      await anew.closeGivingUpLostFiles()
      #expect(Self.atThePath(path)[0] == there[0])
    }
  }

  enum Refused: CaseIterable { case close, emptying }

  /// The answer of the call names the damage alone, so the loss is in `db.lossMet`, which a person's word takes back, and not the damage.
  @Test(arguments: Refused.allCases)
  func aCallThatDamageRefusesNotesALostFileTooAndItsForgettingLeavesTheDamage(_ call: Refused)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      try await Self.readMeetsTheDamage(of: db)
      let damage = db.damageMet
      try #require(damage != nil)
      try FileManager.default.moveItem(atPath: path + "-wal", toPath: path + ".away")
      #expect(db.lossMet == nil)
      switch call {
      case .close: try await db.closeThatAFileFoundDamagedHoldsUp()
      case .emptying:
        let refusal = await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
        guard case .failed(let failure) = refusal, failure.isOfDamagedFiles else {
          Issue.record(
            "wanted the damage from emptyWriteAheadLog(), got \(String(describing: refusal))")
          break
        }
      }
      let lost = [SQLiteLostFile(.log, path: path + "-wal", loss: .missing)]
      #expect(db.lossMet == lossMet(afterLooksThatNamed: lost))
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path + "-wal")
      let there = Self.atThePath(path)
      #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
      #expect(db.lossMet == nil)
      #expect(db.damageMet == damage)
      try await db.closeThatAFileFoundDamagedHoldsUp()
      #expect(Self.atThePath(path) == there)
      await db.closeGivingUpLostFiles()
    }
  }

  /// `writeCopy(to:)` finds by its own count that pages are gone, where SQLite reads zeros and says nothing.
  @Test func aCopyThatMetDamageKeepsTheDatabaseOpenToo() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let there = Self.atThePath(path)
      await #expect(throws: SQLiteError.self) {
        try await db.writeCopy(to: folder.appending(path: "copy.db").path)
      }
      try await db.closeThatAFileFoundDamagedHoldsUp()
      #expect(Self.atThePath(path) == there)
      await db.closeGivingUpLostFiles()
    }
  }

  /// SQLite copies the log by itself after a commit once it has 1000 pages, which one write here has many times.
  @Test func aCommitCopiesNoLogOnceDamageWasMetAndIsCommittedAllTheSame() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let there = Self.atThePath(path)
      try await Self.readMeetsTheDamage(of: db)
      for _ in 0..<2 {
        try await db.writePastTheRefusal { tx in
          try tx.execute("CREATE TABLE IF NOT EXISTS \"big\" (\"body\" BLOB) STRICT")
          try tx.execute("INSERT INTO \"big\" (\"body\") VALUES (zeroblob(6000000))")
        }
      }
      let after = Self.atThePath(path)
      #expect(after[0] == there[0])
      let (log, before) = (try #require(after[1]), try #require(there[1]))
      #expect(log.count > 2000 * 4096)
      #expect(log.prefix(before.count) == before)
      let written: Int64 = try await db.readToRescueRowsByTheWriter { tx in
        try tx.oneValue("SELECT count(*) FROM \"big\"")
      }
      #expect(written == 2)
      await db.closeGivingUpLostFiles()
    }
  }

  /// Once the whole log is in the file, a write begins it anew and writes over its first frames.
  @Test func theLogDoesNotBeginAnewOnceDamageWasMet() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE,
        running: "SELECT count(*) FROM \"n\"; PRAGMA wal_checkpoint(PASSIVE)")
      unsafe sqlite3_close_v2(other)
      try Self.cut(path)
      let before = try #require(Self.atThePath(path)[1])
      try #require(before.count > 0)
      try await Self.readMeetsTheDamage(of: db)
      try await db.writePastTheRefusal { tx in
        try tx.execute("CREATE TABLE \"later\" (\"x\" INTEGER) STRICT")
      }
      let after = try #require(Self.atThePath(path)[1])
      #expect(after.count > before.count)
      #expect(after.prefix(before.count) == before)
      #expect(
        try await db.readToRescueRows { tx in
          try tx.oneValue("SELECT count(*) FROM \"later\"") as Int64
        } == 0)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aVacuumRebuildsNothingOnceDamageWasMet() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try Self.cut(path)
      let there = Self.atThePath(path)
      try await Self.readMeetsTheDamage(of: db)
      let refused = await #expect(throws: SQLiteError.self) { try await db.vacuum() }
      #expect(Self.isOfADamagedFile(refused, at: .vacuum), "\(String(describing: refused))")
      #expect(Self.atThePath(path) == there)
      await db.closeGivingUpLostFiles()
    }
  }

  /// The file is whole, and one write mends the index: the program goes on, empties the log and closes.
  @Test func aFullTextIndexThatDoesNotFitItsTableHoldsUpNeitherTheEmptyingNorTheClose()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.database(folder)
      try await db.write { tx in
        try tx.execute(
          "CREATE VIRTUAL TABLE \"f\" USING fts5(\"body\", content='n', content_rowid='id')")
        try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
        try tx.execute("DELETE FROM \"n\" WHERE \"id\" = 1")
      }
      let met = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          try tx.execute("INSERT INTO \"f\" (\"f\", \"rank\") VALUES ('integrity-check', 1)")
        }
      }
      guard case .failed(let failure) = met else {
        Issue.record(
          "tx.execute of fts5's 'integrity-check' threw \(String(describing: met)), wanted SQLiteError.failed"
        )
        return
      }
      #expect(failure.extendedCode == 267)
      try await db.emptyWriteAheadLog()
      try await db.write { tx in
        try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
        try tx.execute("INSERT INTO \"f\" (\"f\", \"rank\") VALUES ('integrity-check', 1)")
      }
      try await db.emptyWriteAheadLog()
      #expect(Self.atThePath(path)[1] == Data())
      #expect(await db.close() == .closed)
    }
  }

  enum Damage: CaseIterable {
    case pagesOfTheFile, theFirstPage, aPageOfTheLog, theFirstPageInTheLog
  }

  /// SQLite lets go of the log inside the very call that fails, but for the first of these: a look right after that would find no mark, were it set
  /// once the call had returned.
  @Test(arguments: Damage.allCases)
  func theDamageIsKnownBeforeTheReadThatMetItLetsGoOfTheLog(_ damage: Damage) async throws {
    try await withScratch { folder in
      try requireVFSByFileName()
      let path = folder.appending(path: VFSByFileName.actedOnBeforeEachEndOfARead).path
      let db = try SQLiteDatabase(
        path: path, file: .mustBeNew, readers: 1, busyTimeout: longerThanPatience)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
        for _ in 0..<300 {
          try tx.execute(
            "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
        }
      }
      try await db.emptyWriteAheadLog()
      let found = await db.writer.afterTheCalls { $0.damage }
      let its = try #require(found ?? nil)
      let wanted: Int32
      var file: Int32?
      switch damage {
      case .pagesOfTheFile:
        try Self.cut(path)
        wanted = 11
      case .theFirstPage:
        // closed once the database is, as a close drops the locks of this process on the file
        let opened = unsafe open(path, O_WRONLY)
        try #require(unsafe pwrite(opened, [UInt8](repeating: 1, count: 100), 100, 0) == 100)
        file = opened
        wanted = 26
      case .aPageOfTheLog, .theFirstPageInTheLog:
        try await db.write { tx in
          if damage == .aPageOfTheLog {
            try tx.execute("UPDATE \"n\" SET \"body\" = 'x' WHERE \"id\" = 300")
          } else {
            try tx.execute("CREATE TABLE \"o\" (\"x\" INTEGER) STRICT")
          }
        }
        try #require(unsafe truncate(path + "-wal", damage == .aPageOfTheLog ? 100 : 32) == 0)
        wanted = 522
      }
      let known = Events()
      VFSByFileName.once(in: folder) {
        known.add(its.extendedCode == nil ? "no damage is known" : "it is known")
        return SQLITE_OK
      }
      let met = await #expect(throws: SQLiteError.self) {
        try await db.read { tx in _ = try tx.oneValue(Self.count) as Int64 }
      }
      guard case .failed(let failure) = met else {
        Issue.record(
          "db.read of oneValue(Self.count) threw \(String(describing: met)), wanted SQLiteError.failed"
        )
        return
      }
      #expect(failure.extendedCode == wanted)
      #expect(its.extendedCode == wanted)
      #expect(known.list.last == "it is known", "at each end of a read: \(known.list)")
      await db.closeGivingUpLostFiles()
      if let file { close(file) }
    }
  }

  enum Gone: CaseIterable { case aCancelledWrite, aCancelledRead, aReadPastItsLimit }

  /// The begin of a transaction reads the first page. Its caller has gone by then, and is told that alone. So nobody is told of the damage
  /// before the next call that meets it: the database knows of it all the same, and keeps the log.
  @Test(arguments: Gone.allCases, [Int32(11), 26, 522])
  func damageMetByABeginWhoseCallerHasGoneIsKnownToTheDatabase(_ gone: Gone, _ wanted: Int32)
    async throws
  {
    try await withScratch { folder in
      try requireVFSByFileName()
      let path = folder.appending(path: VFSByFileName.actedOnOnceATransactionHasTheLog).path
      let db = try SQLiteDatabase(
        path: path, file: .mustBeNew, readers: 1, busyTimeout: longerThanPatience)
      let found = await db.writer.afterTheCalls { $0.damage }
      let its = try #require(found ?? nil)
      // by another connection, so that none of the database has the first page as it is now: in the file alone, or in the log for 522
      let other = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE,
        running: "CREATE TABLE \"t\" (\"x\" INTEGER) STRICT"
          + (wanted == 522 ? "" : "; PRAGMA wal_checkpoint(TRUNCATE)"))
      defer { unsafe sqlite3_close_v2(other) }
      // closed once the database is, as a close drops the locks of this process on the file
      let file = unsafe open(path, O_WRONLY)
      defer { close(file) }
      let acted = Counter()
      let underWay = Mutex<(call: Task<Void, any Error>, hasEnded: DispatchSemaphore)?>(nil)
      VFSByFileName.once(in: folder) {
        acted.add()
        guard let (call, hasEnded) = underWay.withLock({ $0 }) else { return SQLITE_IOERR }
        if gone != .aReadPastItsLimit { call.cancel() }
        guard hasEnded.wait(timeout: .now() + patience) == .success else { return SQLITE_IOERR }
        let isDamaged =
          switch wanted {
          // the number of pages in the header, far more than there are
          case 11: unsafe pwrite(file, [0, 255, 255, 255] as [UInt8], 4, 28) == 4
          case 26: unsafe pwrite(file, [UInt8](repeating: 1, count: 100), 100, 0) == 100
          default: unsafe truncate(path + "-wal", 32) == 0
          }
        return isDamaged ? SQLITE_OK : SQLITE_IOERR
      }
      var (limit, told) = (Duration.milliseconds(500), (any Error)?.none)
      let deadline = DispatchTime.now() + patience
      // again where a limit had passed before the begin, as where the system gave the thread no turn for so long
      repeat {
        limit = limit * 2
        let (mayBegin, hasEnded) = (
          AsyncStream.makeStream(of: Void.self), DispatchSemaphore(value: 0)
        )
        let call = Task { [limit] in
          defer { hasEnded.signal() }
          for await _ in mayBegin.stream { break }
          switch gone {
          case .aCancelledWrite: try await db.write { _ in }
          case .aCancelledRead: try await db.read { _ in }
          case .aReadPastItsLimit: try await db.read(within: limit) { _ in }
          }
        }
        underWay.withLock { $0 = (call, hasEnded) }
        mayBegin.continuation.yield()
        told = await #expect(throws: (any Error).self) { try await call.value }
      } while acted.now == 0 && DispatchTime.now() < deadline
      if gone == .aReadPastItsLimit {
        #expect(told as? SQLiteError == .timedOut(sql: nil, limit: limit))
      } else {
        #expect(told is CancellationError)
      }
      // the next call on that connection has its turn once the begin has ended
      _ = await (gone == .aCancelledWrite ? db.writer : db.readers).afterTheCalls { _ in }
      #expect(its.extendedCode == wanted)
      try await db.closeThatAFileFoundDamagedHoldsUp()
      await db.closeGivingUpLostFiles()
    }
  }

  /// The connection that rebuilds has every page in its memory, so it does not meet the damage itself: a reader does, while it waits.
  @Test func aVacuumDuringWhichDamageIsMetLeavesTheRebuiltDatabaseInTheLogAndThrows() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await Self.database(folder)
        let other = try SQLiteDatabase(path: path, file: .mustExist)
        let held = try await holds.write(of: other)
        let waiting = holds.keep(try await callWaitingForALock { try await db.vacuum() })
        try Self.cut(path)
        try await Self.readMeetsTheDamage(of: db)
        let before = Self.atThePath(path)
        try await held.end()
        let refused = await #expect(throws: SQLiteError.self) { try await waiting.value }
        #expect(Self.isOfADamagedFile(refused, at: .vacuumCheckpoint), "\(refused as Any)")
        let after = Self.atThePath(path)
        #expect(after[0] == before[0], "nothing is copied into the file")
        #expect(try #require(after[1]).count > #require(before[1]).count)
        await other.closeGivingUpLostFiles()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// In a process of its own, for its standard error.
    @Test func aDatabaseThatIsLetGoAfterDamageWasMetStaysOpenAndSaysSo() async throws {
      let ended = try await #require(
        processExitsWith: .success, observing: [\.standardErrorContent]
      ) {
        try await withScratch { folder in
          let (db, path) = try await Self.database(folder)
          try Self.cut(path)
          let there = Self.atThePath(path)
          try await Self.readMeetsTheDamage(of: db)
          // as the end of a SQLiteDatabase closes the two, and waited for
          await db.readers.closeAndWait()
          await db.writer.closeAndWait()
          let open = try openPaths().count {
            $0.contains(folder.lastPathComponent + "/test.db-wal")
          }
          try #require(open == 1, "the writer has it open")
          try #require(Self.atThePath(path) == there)
        }
      }
      let line = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        line.contains(
          "OneSQLite: a SQLiteDatabase was let go after a call on it had met a damaged file. Nothing was copied or deleted."
        ), "ended by \(ended.exitStatus), it says: \(line)")
      #expect(
        line.contains(
          "What was met: SQLite failed (11): nothing was copied or deleted, as a call on this database has met a damaged file"
        ), "ended by \(ended.exitStatus), it says: \(line)")
    }
  #endif
}
