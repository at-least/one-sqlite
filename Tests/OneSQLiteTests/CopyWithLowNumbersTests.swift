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
        path: folder.appending(path: VFSByFileName.actedOnBeforeEachEndOfARead).path,
        file: .mustBeNew)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
        for x in 1...2000 { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
      }
      return db
    }

    /// The program writes its line once SQLite has written the whole copy, and before the call returns: the copy's journal is gone
    /// then, and the statement has yet to let go of the database that it read.
    @Test(arguments: [[0, 1], [0, 2], [1, 2], [0, 1, 2]] as [[Int32]])
    func whatTheProgramPrintsMeanwhileIsNotInTheCopy(_ closed: [Int32]) async {
      await #expect(processExitsWith: .success) { [closed = closed as [Int32]] in
        try await withScratch { folder in
          let db = try await Self.database(folder)
          let copy = folder.appending(path: "copy.db").path
          let lines = Counter()
          VFSByFileName.once(in: folder) {
            var found = stat()
            guard lines.now == 0, unsafe stat(copy, &found) == 0, found.st_size > 0,
              unsafe access(copy + "-journal", F_OK) != 0
            else { return SQLITE_OK }
            let line = "a line of the program's own log\n"
            for number in [Int32(1), 2] { _ = unsafe write(number, line, line.utf8.count) }
            lines.add()
            return SQLITE_OK
          }
          try await Self.withClosed(closed) { try await db.writeCopy(to: copy) }
          #expect(lines.now == 1, "the line was written once the copy was, and before the return")
          // recorded here: the words of an error that leaves this body are not told
          do { #expect(try await rows(ofDatabaseAt: copy) == Array(1...2000)) } catch {
            Issue.record(error)
          }
          try await db.closeWithEveryFileThere()
        }
      }
    }

    /// The folder gets the number 0 and the copy 1, and there is no third one to move the copy to.
    @Test func aCopyThatCanHaveNoOtherNumberIsRefusedAndNoFileIsLeft() async {
      await #expect(processExitsWith: .success) {
        try await withScratch { folder in
          let db = try await Self.database(folder)
          let copy = folder.appending(path: "copy.db").path
          var limit = rlimit()
          #if canImport(Glibc)
            let openFiles = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
          #else
            let openFiles = RLIMIT_NOFILE
          #endif
          try #require(unsafe getrlimit(openFiles, &limit) == 0)
          let refused = try await Self.withClosed([0, 1]) {
            // no number from 3 on is free below it
            var full = limit
            full.rlim_cur = rlim_t(256)
            try #require(unsafe setrlimit(openFiles, &full) == 0)
            var filling: [Int32] = []
            while case let number = fcntl(2, F_DUPFD_CLOEXEC, 3), number >= 0 {
              filling.append(number)
            }
            defer {
              for number in filling { close(number) }
              _ = unsafe setrlimit(openFiles, &limit)
            }
            return await #expect(throws: SQLiteError.self) { try await db.writeCopy(to: copy) }
          }
          #expect(
            refused?.description.hasPrefix(
              "no copy of the database was written to `\(copy)` (14): the file cannot be made: Too many open files"
            ) == true, "\(String(describing: refused))")
          #expect(!FileManager.default.fileExists(atPath: copy))
          // with the numbers back, the same call at the same path
          try await db.writeCopy(to: copy)
          #expect(try await rows(ofDatabaseAt: copy) == Array(1...2000))
          try await db.closeWithEveryFileThere()
        }
      }
    }
  }
#endif
