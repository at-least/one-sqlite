import Foundation
import OneSQLite
import TestSupport
import Testing

/// A second `SQLiteDatabase` that a program opens at the path of the one it has, to ask the file and not a reader's memory, as
/// README's `stopTheWorkAndEnd` does. The files are read and written by other processes here: this one would let go of its locks on a
/// file by closing it.
@Suite struct SecondDatabaseAtThePathTests {
  private let highest: SQL = "SELECT max(\"id\") FROM \"long\""
  private let check: SQL = "SELECT \"quick_check\" FROM pragma_quick_check"

  private func add(_ keys: ClosedRange<Int>, to db: SQLiteDatabase) async throws {
    let text = String(repeating: "n", count: 500)
    try await db.write { tx in
      for key in keys {
        try tx.execute("INSERT INTO \"long\" (\"id\", \"note\") VALUES (\(key), \(text))")
      }
    }
  }

  private func made(in folder: URL) async throws -> SQLiteDatabase {
    let db = try await freshDatabase(folder)
    try await db.write { tx in
      try tx.execute(
        "CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL) STRICT")
    }
    return db
  }

  /// In WAL, as the file itself is once a program has closed it. `writeCopy(to:)` writes one that is not.
  private func writeAnOlderCopy(of db: SQLiteDatabase, in folder: URL) async throws {
    try await db.writeCopy(to: folder.appending(path: "old").path)
    try #require(try await shell("sqlite3 old 'PRAGMA journal_mode = WAL'", in: folder) == "wal\n")
  }

  /// Every reader then has each page of the file in its memory.
  private func haveEachReaderReadAll(of db: SQLiteDatabase) async throws {
    let check = check
    let readAll: @Sendable (SQLiteReadTx) throws -> Void = { tx in
      _ = try tx.values(check) as [String]
    }
    try await withReadersHeld(db.readerCount, of: db, eachAfter: readAll) {}
  }

  private func answers(of db: SQLiteDatabase) async throws -> (highest: Int, lines: [String]) {
    let (highest, check) = (highest, check)
    return try await db.read { tx in (try tx.oneValue(highest), try tx.values(check)) }
  }

  /// `inTheLog`: how many rows are written once the older copy is over the file, by the connection that has the newer pages.
  @Test(.timeLimit(.minutes(testLimitInMinutes)), arguments: [0, 1, 40])
  func itSeesAnOlderCopyThatTheReadersOfTheFirstHide(inTheLog: Int) async throws {
    try await withScratch { folder in
      let db = try await made(in: folder)
      try await add(1...300, to: db)
      try await writeAnOlderCopy(of: db, in: folder)
      try await add(301...600, to: db)
      try await db.emptyWriteAheadLog()
      try await haveEachReaderReadAll(of: db)
      #expect(try await shell("cat old > test.db", in: folder) == "")
      if inTheLog > 0 { try await add(601...600 + inTheLog, to: db) }

      if inTheLog == 0 {
        let ofTheFirst = try await answers(of: db)
        #expect(ofTheFirst.highest == 600, "a reader answers from its memory")
        #expect(ofTheFirst.lines == ["ok"], "a reader answers from its memory")
      }
      let second = try SQLiteDatabase(
        path: folder.appending(path: "test.db").path, file: .mustExist)
      let isTold: Bool
      do {
        let ofTheSecond = try await answers(of: second)
        isTold = ofTheSecond.highest < 600 + inTheLog || ofTheSecond.lines != ["ok"]
      } catch SQLiteError.failed(let failure) {
        isTold = failure.isOfDamagedFiles
      }
      #expect(isTold)
      await second.closeGivingUpLostFiles()
      await db.closeGivingUpLostFiles()
    }
  }

  /// The bytes from 100 to 119 of a `-shm` file are the marks of the readers (https://sqlite.org/walformat.html, 2.1).
  private func bytes(in folder: URL, as name: String) async throws -> [Data] {
    let said = try await shell(
      "mkdir \(name); for end in '' -wal -shm; do cp test.db$end \(name)/f$end; done", in: folder)
    try #require(said == "", "the shell printed \(said)")
    var files = try ["", "-wal", "-shm"].map {
      try Data(contentsOf: folder.appending(path: "\(name)/f\($0)"))
    }
    files[2].replaceSubrange(100..<120, with: Data(count: 20))
    return files
  }

  @Test(.timeLimit(.minutes(testLimitInMinutes)), arguments: [true, false], [true, false])
  func itWritesNothingAndTheFirstKeepsItsLocks(logIsEmpty: Bool, isOlder: Bool) async throws {
    try await withScratch { folder in
      let db = try await made(in: folder)
      try await add(1...300, to: db)
      try await writeAnOlderCopy(of: db, in: folder)
      try await add(301...600, to: db)
      try await db.emptyWriteAheadLog()
      if isOlder { #expect(try await shell("cat old > test.db", in: folder) == "") }
      if !logIsEmpty { try await add(601...620, to: db) }
      let before = try await bytes(in: folder, as: "before")
      #expect(before[1].isEmpty == logIsEmpty)

      let second = try SQLiteDatabase(
        path: folder.appending(path: "test.db").path, file: .mustExist)
      _ = try? await answers(of: second)
      #expect(try await bytes(in: folder, as: "during") == before)
      // it opens the database, reads and closes it as the last one to do so where no lock is held
      let other = "sqlite3 test.db 'SELECT count(*) > 0 FROM sqlite_schema'"
      #expect(try await shell(other, in: folder) == "1\n")
      await second.closeGivingUpLostFiles()
      #expect(try await bytes(in: folder, as: "after") == before)
      #expect(try await shell(other, in: folder) == "1\n")
      #expect(try await bytes(in: folder, as: "then") == before, "another process ended the log")
      await db.closeGivingUpLostFiles()
    }
  }

  @Test(.timeLimit(.minutes(testLimitInMinutes)))
  func anOlderCopyThatIsNotInWALIsRefusedAndStaysAsItIs() async throws {
    try await withScratch { folder in
      let db = try await made(in: folder)
      try await add(1...300, to: db)
      try await db.writeCopy(to: folder.appending(path: "old").path)
      try await add(301...600, to: db)
      try await db.emptyWriteAheadLog()
      try await haveEachReaderReadAll(of: db)
      #expect(try await shell("cat old > test.db", in: folder) == "")
      let before = try await bytes(in: folder, as: "before")

      let refused = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(
          path: folder.appending(path: "test.db").path, file: .mustExist, busyTimeout: .seconds(1))
      }
      if case .cannotOpen(_, _, let failure) = refused {
        #expect(failure.code == 5)
      } else {
        Issue.record(
          "the open threw \(refused.map { "\($0)" } ?? "no SQLiteError"), want cannotOpen")
      }
      #expect(try await bytes(in: folder, as: "after") == before)
      #expect(
        try await shell("ls", in: folder)
          == "after\nbefore\nold\ntest.db\ntest.db-shm\ntest.db-wal\n")
      #expect(try await answers(of: db).highest == 600, "the readers of the first keep the rows")
      await db.closeGivingUpLostFiles()
    }
  }
}
