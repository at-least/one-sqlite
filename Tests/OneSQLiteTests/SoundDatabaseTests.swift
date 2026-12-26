import CSQLite
import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// Nothing takes the mark of a damaged file from a database before its end (`DamageMet`), so what says nothing of its own file and log must
/// not set it: such a database could never be closed or have its log emptied again.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct SoundDatabaseTests {
  /// The log is emptied first, and the database then closed: a mark refuses each.
  private static func closeOnceEmptied(_ db: SQLiteDatabase) async throws -> SQLiteClose {
    try await db.emptyWriteAheadLog()
    return await db.close()
  }

  /// Empties the log as another program does, in the moment that `once(in:_:)` gives it.
  private static func emptyTheLogOnce(in folder: URL, of path: String) -> Events {
    let done = Events()
    VFSByFileName.once(in: folder) {
      do {
        let other = try unsafe otherConnection(
          path, flags: SQLITE_OPEN_READWRITE, running: "PRAGMA wal_checkpoint(TRUNCATE)")
        unsafe sqlite3_close_v2(other)
        var found = stat()
        done.add(
          unsafe stat(path + "-wal", &found) == 0 && found.st_size == 0
            ? "the log was emptied" : "the log has bytes still")
      } catch { done.add("\(error)") }
      return SQLITE_OK
    }
    return done
  }

  private static func databaseGrownInItsLog(_ folder: URL) async throws -> (
    SQLiteDatabase, path: String
  ) {
    try requireVFSByFileName()
    let path = try realPath(folder) + "/" + VFSByFileName.actedOnBeforeAPartOfItsLogIsRead
    let db = try SQLiteDatabase(path: path, file: .mustBeNew, readers: 1, busyTimeout: .seconds(5))
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"body\" TEXT NOT NULL) STRICT")
      for _ in 0..<100 {
        try tx.execute(
          "INSERT INTO \"n\" (\"body\") VALUES (\(String(repeating: "n", count: 900)))")
      }
    }
    return (db, path)
  }

  /// `writeCopy(to:)` counts the pages that the file lacks and looks for them in the log, frame by frame and in no transaction.
  @Test func aLogThatIsEmptiedWhileACopyLooksForPagesInItDoesNotMarkTheDatabase() async throws {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseGrownInItsLog(folder)
      let done = Self.emptyTheLogOnce(in: folder, of: path)
      let copy = folder.appending(path: "copy.db").path
      try await db.writeCopy(to: copy)
      #expect(done.list == ["the log was emptied"])
      let copied = try SQLiteDatabase(path: copy, file: .mustExist)
      #expect(try await copied.read { try $0.oneValue("SELECT count(*) FROM \"n\"") as Int } == 100)
      try await copied.closeWithEveryFileThere()
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }

  /// `lostFiles()` looks so on a FAT or exFAT volume of a Mac alone.
  @Test func aLogThatIsEmptiedWhileItIsComparedWithTheOneAtItsPathDoesNotMarkTheDatabase()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await Self.databaseGrownInItsLog(folder)
      let done = Self.emptyTheLogOnce(in: folder, of: path)
      let isIts = await db.readers.afterTheCalls {
        $0.holdsWhatItsLogHolds(Array((path + "-wal").utf8CString))
      }
      #expect(isIts == true)
      #expect(done.list == ["the log was emptied"])
      #expect(try await Self.closeOnceEmptied(db) == .closed)
    }
  }
}
