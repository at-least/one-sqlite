import CSQLite
import Foundation
import TestSupport
import Testing

@testable import OneSQLite

// iOS starts no other program.
#if !os(iOS)
  /// `db.writeCopy(to:)` in a program that closed its standard input, output or error after it had opened the database, as one that
  /// puts itself into the background can: the next file that is opened gets the lowest number that is free. Each in a process of its
  /// own, which has these numbers for itself alone.
  @Suite(.timeLimit(.minutes(testLimitInMinutes))) struct CopyWithLowNumbersTests {
    /// Every number from 0 to 2, kept by another number and put back at the end: a file that a test's own code opens gets none of them.
    private static func withClosed<T>(_ closed: [Int32], _ body: () async throws -> T) async throws
      -> T
    {
      let kept = try (Int32(0)...2).map { number in
        let other = fcntl(number, F_DUPFD_CLOEXEC, 3)
        try #require(other >= 0, "no other number was given for \(number): errno \(errno)")
        return (number, other)
      }
      for number in closed { close(number) }
      defer {
        for (number, other) in kept {
          _ = dup2(other, number)
          close(other)
        }
      }
      return try await body()
    }

    private static func database(_ folder: URL) async throws -> SQLiteDatabase {
      try requireVFSByFileName()
      let db = try SQLiteDatabase(
        path: folder.appending(path: VFSByFileName.actedOnAtEachPragma).path, file: .mustBeNew)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
        for x in 1...2000 { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
      }
      return db
    }

    /// The program writes its line twice, each time as the package runs a PRAGMA on the database: once the copy's file is made and
    /// SQLite has yet to open it, as it has no byte, and once SQLite has written the whole copy and the call has yet to return, as
    /// the copy's journal is gone then.
    @Test(arguments: [[0, 1], [0, 2], [1, 2], [0, 1, 2]] as [[Int32]])
    func whatTheProgramPrintsMeanwhileIsNotInTheCopy(_ closed: [Int32]) async {
      await #expect(processExitsWith: .success) { [closed = closed as [Int32]] in
        try await withScratch { folder in
          let db = try await Self.database(folder)
          let copy = folder.appending(path: "copy.db").path
          let lines = Events()
          VFSByFileName.once(in: folder) {
            var found = stat()
            guard unsafe stat(copy, &found) == 0 else { return SQLITE_OK }
            let moment: String
            if found.st_size == 0 {
              moment = "before SQLite opened the copy"
            } else if unsafe access(copy + "-journal", F_OK) != 0 {
              moment = "once the copy was written"
            } else {
              return SQLITE_OK
            }
            guard !lines.list.contains(moment) else { return SQLITE_OK }
            let line = "a line of the program's own log\n"
            for number in [Int32(1), 2] { _ = unsafe write(number, line, line.utf8.count) }
            lines.add(moment)
            return SQLITE_OK
          }
          // recorded here: the words of an error that leaves this body are not told
          do {
            try await Self.withClosed(closed) { try await db.writeCopy(to: copy) }
            #expect(try await rows(ofDatabaseAt: copy) == Array(1...2000))
          } catch {
            Issue.record(error)
          }
          #expect(lines.list == ["before SQLite opened the copy", "once the copy was written"])
          #expect(db.damageMet == nil)
          try await db.closeWithEveryFileThere()
        }
      }
    }
  }
#endif
