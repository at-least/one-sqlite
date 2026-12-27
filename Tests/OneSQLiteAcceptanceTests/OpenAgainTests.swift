import Foundation
import OneSQLite
import TestSupport
import Testing

/// By `SQLiteError.openAgain` a program knows, with no look at the words, whether it may open the path again by itself. That it may not
/// before the steps, wherever the words forbid it, WordsInALogThatCutsThemTests holds of each such refusal; too many open files
/// ExpectedFileTests has, no thread ThreadRefusedTests, and another journal mode OpenTests.
@Suite struct OpenAgainTests {
  private func answer(
    _ path: String, _ file: SQLiteFile = .mustExist, busyTimeout: Duration = .zero
  )
    throws -> SQLiteOpenAgain
  {
    try #require(throws: SQLiteError.self) {
      _ = try SQLiteDatabase(path: path, file: file, busyTimeout: busyTimeout)
    }.openAgain
  }

  @Test func anOpenThatNoStartMendsWaitsForAPerson() async throws {
    try await withScratch { folder in
      let home = try realPath(folder)
      try await freshDatabase(folder).closeWithEveryFileThere()
      let path = home + "/test.db"
      #expect(try answer("") == .notBeforeSomethingIsMended)
      #expect(try answer(":memory:", .madeIfMissing) == .notBeforeSomethingIsMended)
      #expect(try answer("a\0b") == .notBeforeSomethingIsMended)
      #expect(try answer(home, .madeIfMissing) == .notBeforeSomethingIsMended, "a folder")
      #expect(
        try answer(home + "/none/app.db", .madeIfMissing) == .notBeforeSomethingIsMended,
        "its folder is not there")
      #expect(try answer(path, .mustBeNew) == .notBeforeSomethingIsMended)
      try FileManager.default.createDirectory(
        atPath: path + "-wal", withIntermediateDirectories: false)
      #expect(try answer(path) == .notBeforeSomethingIsMended, "a folder where its log has to be")
      try FileManager.default.removeItem(atPath: path + "-wal")
      try #require(unsafe chmod(path, 0) == 0)
      if permissionsBind(orSayNotHeld: "the answer for a database of no permissions") {
        #expect(try answer(path) == .notBeforeSomethingIsMended)
      }
      try #require(unsafe chmod(path, 0o444) == 0)
      if permissionsBind(orSayNotHeld: "the answer for a database that may only be read") {
        #expect(try answer(path) == .notBeforeSomethingIsMended)
      }
    }
  }

  @Test func aLostDatabaseWaitsForTheSteps() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/app.db"
      #expect(try answer(path) == .notBeforeTheSteps, "no file")
      try Data().write(to: URL(filePath: path))
      #expect(try answer(path) == .notBeforeTheSteps, "an empty file")
      try Data("a log".utf8).write(to: URL(filePath: path + "-wal"))
      #expect(try answer(path, .madeIfMissing) == .notBeforeTheSteps, "a log without its database")
      try Data("no database is here".utf8).write(to: URL(filePath: path))
      #expect(try answer(path) == .notBeforeTheSteps, "a file of another kind")
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    @Test func anOpenThatMetTheLockOfAnotherProgramCanGoThroughByItself() async throws {
      try await withScratch { folder in
        let path = try realPath(folder) + "/app.db"
        let go = folder.appending(path: "go").path
        try #require(unsafe mkfifo(go, 0o600) == 0)
        let program = try Child(
          try productsFolder().appending(path: "sqlite3").path,
          arguments: [
            path, "CREATE TABLE \"t\" (\"x\" INTEGER)", "BEGIN EXCLUSIVE",
            ".shell echo locked; cat '\(go)'",
          ])
        try #require(try await program.nextLine() == "locked")
        #expect(try answer(path) == .canGoThroughByItself)
        _ = try await onAThreadOfItsOwn {
          try Data().write(to: URL(filePath: go))
          return try program.toItsEnd(within: patience, awaiting: "the end of the program")
        }
      }
    }
  #endif

  @Test func anErrorOfAnOpenDatabaseWaitsForTheStepsOnlyWhereItsFilesCanBeLost() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let mistake = await #expect(throws: SQLiteError.self) {
        try await db.read { tx in try tx.rows("SELECT \"y\" FROM \"none\"") }
      }
      #expect(mistake?.openAgain == .canGoThroughByItself)
      let path = try realPath(folder) + "/test.db"
      try FileManager.default.removeItem(atPath: path)
      let lost = await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
      #expect(lost?.openAgain == .notBeforeTheSteps)
      await db.closeGivingUpLostFiles()
    }
  }
}
