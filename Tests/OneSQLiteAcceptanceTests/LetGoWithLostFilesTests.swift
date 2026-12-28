import Foundation
import OneSQLite
import TestSupport
import Testing

/// A database that is let go without a close closes itself. Where a file of it is lost, the open files of this process can be the last
/// place where the rows are.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct LetGoWithLostFilesTests {
  private func atThePath(_ path: String) -> [Data?] {
    ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
  }

  private func openFiles(in folder: URL, of name: String = "") throws -> Int {
    try openPaths().count { $0.contains(folder.lastPathComponent) && $0.contains(name) }
  }

  /// Each connection has the log open once, and the one that writes keeps it.
  private func untilTheReadersAreClosed(in folder: URL) async throws {
    try await until(
      { try openFiles(in: folder, of: "-wal") == 1 },
      awaiting: "the log to be open in the connection that writes alone")
  }

  /// The row 1 is in the file, and the row 2 in the log alone.
  private func letGo(in folder: URL, once befall: (String) throws -> Void) async throws -> [Data?] {
    let db = try await freshDatabase(folder)
    let path = try realPath(folder) + "/test.db"
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
    try befall(path)
    return atThePath(path)
  }

  @Test(arguments: FateOfTheFiles.allCases)
  func whatIsAtThePathStaysAsItWasAndTheLostFilesStayOpen(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let there = try await letGo(in: folder) { _ = try fate.befall($0) }
      try await untilTheReadersAreClosed(in: folder)
      #expect(atThePath(try realPath(folder) + "/test.db") == there)
      #expect(try openFiles(in: folder, of: "test.db") > 1, "the file is open too")
    }
  }

  @Test func oneWithEveryFileThereIsClosed() async throws {
    try await withScratch { folder in
      _ = try await letGo(in: folder) { _ in }
      try await until({ try openFiles(in: folder) == 0 }, awaiting: "the end of its open files")
      let path = try realPath(folder) + "/test.db"
      // the log can stay, as five connections close at once and none may be the last
      #expect(try await rows(ofDatabaseAt: path) == [1, 2])
    }
  }

  #if os(Linux)
    /// As README's "Take a deleted file out of a program on Linux" does.
    @Test func theDeletedFileAndItsLogAreTakenOutOfTheProcessWithEveryRow() async throws {
      try await withScratch { folder in
        _ = try await letGo(in: folder) { path in
          for end in ["", "-wal", "-shm"] { try FileManager.default.removeItem(atPath: path + end) }
        }
        try await untilTheReadersAreClosed(in: folder)
        let fd = "/proc/self/fd/"
        let deleted = try realPath(folder) + "/test.db"
        for end in ["", "-wal"] {
          let descriptor = try FileManager.default.contentsOfDirectory(atPath: fd).first {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: fd + $0))
              == "\(deleted)\(end) (deleted)"
          }
          // read from its start, whatever place the descriptor stands at
          let bytes = try Data(contentsOf: URL(filePath: fd + #require(descriptor)))
          try bytes.write(to: folder.appending(path: "out.db" + end))
        }
        #expect(try await rows(ofDatabaseAt: folder.appending(path: "out.db").path) == [1, 2])
      }
    }
  #endif

  // iOS starts no other program.
  #if !os(iOS)
    @Test func aLineOnTheStandardErrorSaysWhatIsLostAndWhatIsNotToBeDone() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path, arguments: [path],
          joiningErrors: true)
        let line = try await program.nextLine() ?? "nothing"
        #expect(try program.kill() == SIGKILL)
        #expect(
          line.hasPrefix(
            "OneSQLite: a SQLiteDatabase was let go, or closed, while a file of it is lost. Nothing was copied or deleted. This program, the process "
          ), "\(line)")
        let address = try #require(line.firstRange(of: "#watch-the-files-of-an-open-database"))
        #expect(line[..<address.upperBound].utf8.count <= 900, "a log can cut the rest")
        #expect(
          line.contains(
            "do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database in their order; the path they call F is `\(path)`, and the path they call L is `\(path)-wal`. What is lost: nothing is at `\(path)-wal` any more"
          ), "\(line)")
      }
    }
  #endif

  #if os(macOS)
    /// With that word the program ends once the threads of the database have, which it finds in Linux's /proc/self/task alone.
    @Test func theProgramRefusesToLoseTheReaderOfItsErrorsOffLinux() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [path, "--nobody-reads-its-errors"], joiningErrors: true)
        let ended = try await onAThreadOfItsOwn {
          try program.toItsEnd(
            within: patience, awaiting: "the end of a program that refuses a word")
        }
        #expect(ended.status == 2)
        #expect(
          ended.printed.hasPrefix(
            "OneSQLiteLetGoChild got --nobody-reads-its-errors, wanted the path of a database file alone on this system"
          ), "\(ended.printed)")
        #expect(!FileManager.default.fileExists(atPath: path))
      }
    }
  #endif

  #if os(Linux)
    /// The line on the standard error is a write that sends SIGPIPE there, which would end the program, and what it keeps open with it.
    @Test func aProgramWhoseStandardErrorNobodyReadsGoesOn() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [path, "--nobody-reads-its-errors"])
        let ended = try await onAThreadOfItsOwn {
          try program.toItsEnd(
            within: patience, awaiting: "the end of a program that let a database go")
        }
        #expect(ended.status == 0, "\(SIGPIPE) is SIGPIPE")
        #expect(ended.printed == "it goes on\n")
      }
    }

    /// Else the test above could take it for a program that the lost line has ended.
    @Test func theProgramWhoseStandardErrorNobodyReadsSaysWhyItsSetUpFailed() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        try Data().write(to: URL(filePath: path))
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [path, "--nobody-reads-its-errors"], joiningErrors: true)
        let ended = try await onAThreadOfItsOwn {
          try program.toItsEnd(
            within: patience, awaiting: "the end of a program that cannot make its database")
        }
        #expect(ended.status == 3, "\(SIGPIPE) is SIGPIPE")
        #expect(
          ended.printed.hasPrefix(
            "OneSQLiteLetGoChild could not make a database and delete its log: something is at `\(path)` already"
          ), "\(ended.printed)")
      }
    }
  #endif
}
