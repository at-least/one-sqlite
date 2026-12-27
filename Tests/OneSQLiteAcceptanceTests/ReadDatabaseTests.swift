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
      #expect(ended.printed.hasPrefix("app.db was not opened: "), "it printed \(ended.printed)")
      #expect(try Self.contents(of: folder) == before)
    }
  }

  @Test func theLinesOfREADMEReadTheRowsOfTheFileAndOfItsLog() async throws {
    try await withScratch { folder in
      try await Self.leaveADatabase(in: folder)
      let before = try Self.contents(of: folder)
      let lines = try Self.linesOfREADME()
      #expect(try await shell(lines, in: folder) == "1\n", "the one table")
      #expect(
        try await shell(lines + "\nreadDatabase app.db 'SELECT \"x\" FROM \"t\"'", in: folder)
          == "1\n1\n2\n")
      let after = try Self.contents(of: folder)
      #expect(after.filter { $0.key != "app.db-shm" } == before)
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
