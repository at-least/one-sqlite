import Foundation
import OneSQLite
import TestSupport
import Testing

/// What README has a person or a script do before `sqlite3` opens the file of a database.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct ReadDatabaseTests {
  /// README's lines, and what is asked with them.
  private static func linesOfREADME() throws -> String {
    let readme = try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
    let lines = readme.split(separator: "\n", omittingEmptySubsequences: false)
    let start = try #require(
      lines.firstIndex(of: "readDatabase() {"), "README has no line `readDatabase() {`")
    let end = try #require(
      lines[start...].firstIndex(of: "```"), "README does not end the block of `readDatabase() {`")
    return lines[start..<end].joined(separator: "\n")
  }

  /// Without the lines that ask `app.db` something.
  private static func functionOfREADME() throws -> String {
    let lines = try linesOfREADME()
    let end = try #require(lines.range(of: "\n}\n"), "README's readDatabase() has no line `}`")
    return String(lines[..<end.upperBound])
  }

  /// A database with the row 1 in its file and the row 2 in its log alone, as after a `kill -9`.
  private static func leaveADatabase(in folder: URL) async throws {
    let path = folder.appending(path: "app.db").path
    let db = try SQLiteDatabase(path: path, file: .mustBeNew)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER) STRICT")
      try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
    }
    _ = try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
    let files = try ["", "-wal"].map { try Data(contentsOf: URL(filePath: path + $0)) }
    try await db.closeWithEveryFileThere()
    for (end, bytes) in zip(["", "-wal"], files) {
      try bytes.write(to: URL(filePath: path + end))
    }
  }

  private static func contents(of folder: URL) throws -> [String: Data] {
    try Dictionary(
      uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map {
        ($0, try Data(contentsOf: folder.appending(path: $0)))
      })
  }

  enum AtThePath: String, CaseIterable, CustomTestStringConvertible {
    case empty = "an empty file"
    case oneByte = "a file with the one byte of an empty one on a FAT volume on an Apple system"
    case nothing = "no file"
    case linkToAnEmptyOne = "a link to an empty file"
    var testDescription: String { rawValue }

    func leave(in folder: URL) throws {
      let (files, path) = (FileManager.default, folder.appending(path: "app.db").path)
      switch self {
      case .empty: try Data().write(to: URL(filePath: path))
      case .oneByte: try Data("S".utf8).write(to: URL(filePath: path))
      case .nothing: try files.removeItem(atPath: path)
      case .linkToAnEmptyOne:
        try files.removeItem(atPath: path)
        try files.moveItem(
          atPath: path + "-wal", toPath: folder.appending(path: "real.db-wal").path)
        try Data().write(to: folder.appending(path: "real.db"))
        try files.createSymbolicLink(atPath: path, withDestinationPath: "real.db")
      }
    }
  }

  @Test(arguments: AtThePath.allCases)
  func theLinesOfREADMELeaveTheLogWhereTheFileHasNoDatabase(_ found: AtThePath) async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      try found.leave(in: folder)
      let before = try Self.contents(of: folder)
      let ended = try await shellToItsEnd(try Self.linesOfREADME(), in: folder)
      #expect(ended.status == 1)
      #expect(ended.printed.hasPrefix("./app.db was not opened: "), "it printed \(ended.printed)")
      #expect(try Self.contents(of: folder) == before)
    }
  }

  @Test func theLinesOfREADMEReadTheRowsOfTheFileAndOfItsLog() async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      let before = try Self.contents(of: folder)
      let lines = try Self.linesOfREADME()
      #expect(
        try await shell(lines, in: folder) == "1\n[{\"name\":\"t\"}]\n",
        "the number of the tables, and then their names, by an option after the path")
      #expect(
        try await shell(lines + "\nreadDatabase app.db 'SELECT \"x\" FROM \"t\"'", in: folder)
          == "1\n[{\"name\":\"t\"}]\n1\n2\n")
      let after = try Self.contents(of: folder)
      #expect(after.filter { $0.key != "app.db-shm" } == before)
    }
  }

  /// A first word that `sqlite3` by itself takes for something else than the name of a file.
  enum FirstWord: String, CaseIterable, CustomTestStringConvertible {
    case option = "-csv"
    case uri = "file:app.db?mode=ro"
    var testDescription: String { rawValue }
  }

  /// `app.db` is empty, with a log, and a sound database has the word for its name: that one is asked, and `app.db` is a statement to it.
  @Test(arguments: FirstWord.allCases)
  func whatTheLinesOfREADMELookedAtIsWhatTheyOpen(_ word: FirstWord) async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      try FileManager.default.copyItem(
        at: folder.appending(path: "app.db"), to: folder.appending(path: word.rawValue))
      try AtThePath.empty.leave(in: folder)
      let before = try Self.contents(of: folder)
      let ended = try await shellToItsEnd(
        try Self.functionOfREADME() + "readDatabase '\(word.rawValue)' app.db 'SELECT 1'",
        in: folder)
      let after = try Self.contents(of: folder)
      #expect(
        after.filter { !$0.key.hasPrefix(word.rawValue + "-") } == before,
        "it left \(after.keys.sorted()), and printed \(ended.printed)")
    }
  }

  @Test func theLinesOfREADMEReadAFileWhoseNameBeginsAsAnOption() async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      for end in ["", "-wal"] {
        try FileManager.default.moveItem(
          at: folder.appending(path: "app.db" + end), to: folder.appending(path: "-app.db" + end))
      }
      let before = try Self.contents(of: folder)
      #expect(
        try await shell(
          try Self.functionOfREADME() + "readDatabase -app.db 'SELECT \"x\" FROM \"t\"'", in: folder
        )
          == "1\n2\n")
      #expect(try Self.contents(of: folder).filter { $0.key != "-app.db-shm" } == before)
    }
  }

  @Test func theLinesOfREADMESayThatAFileIsThereWhichThisUserMayNotRead() async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      let before = try Self.contents(of: folder)
      let path = folder.appending(path: "app.db").path
      try #require(unsafe chmod(path, 0) == 0)
      let ended = try await shellToItsEnd(
        try Self.functionOfREADME() + "readDatabase app.db 'SELECT 1'", in: folder)
      try #require(unsafe chmod(path, 0o600) == 0)
      #expect(try Self.contents(of: folder) == before)
      guard permissionsBind(orSayNotHeld: "what README's readDatabase says of a file of mode 000")
      else { return }
      #expect(ended.status == 1)
      #expect(
        ended.printed.hasPrefix(
          "./app.db was not opened: it is there, and this user may not read it."))
      #expect(ended.printed.split(separator: "\n").count == 1, "it printed \(ended.printed)")
      #expect(!ended.printed.contains("test:"), "it printed \(ended.printed)")
    }
  }

  /// README quotes both errors.
  @Test(arguments: [
    (withALog: false, words: "attempt to write a readonly database"),
    (withALog: true, words: "unable to open database file"),
  ])
  func theLinesOfREADMEFailInAFolderThatThisUserMayNotWriteTo(
    _ log: (withALog: Bool, words: String)
  )
    async throws
  {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      if !log.withALog {
        try FileManager.default.removeItem(at: folder.appending(path: "app.db-wal"))
      }
      let before = try Self.contents(of: folder)
      try #require(unsafe chmod(folder.path, 0o500) == 0)
      let ended = try await shellToItsEnd(
        try Self.functionOfREADME() + "readDatabase app.db 'SELECT \"x\" FROM \"t\"'", in: folder)
      try #require(unsafe chmod(folder.path, 0o700) == 0)
      guard permissionsBind(orSayNotHeld: "that sqlite3 -readonly fails in a folder of mode 500")
      else { return }
      #expect(ended.status != 0)
      #expect(ended.printed.contains(log.words), "it printed \(ended.printed)")
      #expect(try Self.contents(of: folder) == before)
    }
  }

  /// `echo` of dash and of zsh ends its line at `\c`.
  @Test func theMessageOfREADMEsLinesIsWholeWhereThePathHasABackslash() async throws {
    try await withScratch { folder in
      let ended = try await shellToItsEnd(
        try Self.functionOfREADME() + "readDatabase 'a\\cb.db' 'SELECT 1'", in: folder)
      #expect(ended.status == 1)
      #expect(ended.printed.hasPrefix("./a\\cb.db was not opened: "), "it printed \(ended.printed)")
      #expect(
        ended.printed.hasSuffix("#an-empty-file-without-a-log\n"), "it printed \(ended.printed)")
      #expect(try Self.contents(of: folder) == [:])
    }
  }

  /// Why README has those lines. Where a release of SQLite no longer does this, README's paragraph on `sqlite3 -readonly` at the end of
  /// "Use" is wrong, with the lines and with what "Ask a statement's plan" says of it: change the three.
  @Test func sqlite3DeletesTheLogBesideAnEmptyFileAlsoWhereItIsToReadOnly() async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      try AtThePath.empty.leave(in: folder)
      _ = try await shellToItsEnd("sqlite3 -readonly app.db 'SELECT 1 FROM \"t\"'", in: folder)
      #expect(
        try Self.contents(of: folder).keys.sorted() == ["app.db"],
        "sqlite3 -readonly left the log beside an empty file: see what README says of it, as this test's documentation tells"
      )
    }
  }
}
