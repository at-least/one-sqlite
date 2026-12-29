import Foundation
import OneSQLite
import TestSupport
import Testing

#if os(macOS)
  private let isMacOS = true
#else
  private let isMacOS = false
#endif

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
            "OneSQLite: a SQLiteDatabase was let go after a file of it was lost. Nothing was copied or deleted. This program, the process "
          ), "\(line)")
        let address = try #require(line.firstRange(of: "#watch-the-files-of-an-open-database"))
        #expect(line[..<address.upperBound].utf8.count <= 900, "a log can cut the rest")
        #expect(
          line.contains(
            "do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database in their order; the path they call F is `\(path)`, and the path they call L is `\(path)-wal`. What was lost: nothing is at `\(path)-wal` any more"
          ), "\(line)")
      }
    }

    /// The program has told its user of the loss in its own words by then, and a second text would contradict them.
    @Test func noLineIsWrittenOfALossThatTheLastCloseTold() async throws {
      let printed = try await letGoAfterACloseThatToldOfTheLog(losingSince: "nothing")
      #expect(printed == "it goes on\n")
    }

    @Test func aLossSinceTheLastCloseIsWrittenWithTheOneThatItTold() async throws {
      let printed = try await letGoAfterACloseThatToldOfTheLog(losingSince: "file")
      #expect(printed.hasPrefix("OneSQLite: a SQLiteDatabase was let go after"), "\(printed)")
      let told = try #require(printed.firstRange(of: "What was lost: "), "\(printed)")
      #expect(printed[told.upperBound...].contains("test.db` any more"), "\(printed)")
      #expect(printed[told.upperBound...].contains("test.db-wal` any more"), "\(printed)")
      #expect(printed.hasSuffix("it goes on\n"), "\(printed)")
    }

    private func letGoAfterACloseThatToldOfTheLog(losingSince lost: String) async throws -> String {
      try await withScratch { folder in
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [
            try realPath(folder) + "/test.db", "--its-close-told-the-loss", lost,
          ], joiningErrors: true)
        let ended = try await onAThreadOfItsOwn {
          try program.toItsEnd(
            within: patience, awaiting: "the end of a program that let a database go")
        }
        try #require(ended.status == 0, "\(ended.printed)")
        return ended.printed
      }
    }

    /// The program sets SIGPIPE to end it. The line is a write that raises that signal, which would end what the program keeps open
    /// too: on Linux for the thread that writes, which blocks it, and on macOS for the whole process, where no mask of that thread's
    /// holds it, so that the open file is told to raise none, or nothing is written.
    @Test(arguments: ["pipe", "socket"])
    func aProgramWhoseStandardErrorNobodyReadsGoesOn(_ errors: String) async throws {
      let ended = try await letGoWhereNobodyReads(errors)
      #expect(ended.status == 0, "\(SIGPIPE) is SIGPIPE")
      #if os(macOS)
        // off again, as another program that has the same open file could count on the signal to end it
        #expect(ended.printed == "it goes on\nF_GETNOSIGPIPE of its standard error: 0\n")
      #else
        #expect(ended.printed == "it goes on\n")
      #endif
    }

    @Test(
      .enabled(
        if: isMacOS,
        "Linux has no F_SETNOSIGPIPE, so the program has no such case there: macOS's half of the gate runs this test"
      ))
    func aStandardErrorThatTheProgramToldToRaiseNoSIGPIPERaisesNoneAfterTheLine() async throws {
      let ended = try await letGoWhereNobodyReads("pipe-without-sigpipe")
      #expect(ended.status == 0, "\(SIGPIPE) is SIGPIPE")
      #expect(ended.printed == "it goes on\nF_GETNOSIGPIPE of its standard error: 1\n")
    }

    private func letGoWhereNobodyReads(_ errors: String) async throws -> Child.Ended {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [path, "--nobody-reads-its-errors", errors])
        return try await onAThreadOfItsOwn {
          try program.toItsEnd(
            within: patience, awaiting: "the end of a program that let a database go")
        }
      }
    }

    /// Else `aProgramWhoseStandardErrorNobodyReadsGoesOn` could take it for a program that the lost line has ended.
    @Test func theProgramWhoseStandardErrorNobodyReadsSaysWhyItsSetUpFailed() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        try Data().write(to: URL(filePath: path))
        let program = try Child(
          try productsFolder().appending(path: "OneSQLiteLetGoChild").path,
          arguments: [path, "--nobody-reads-its-errors", "pipe"], joiningErrors: true)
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
