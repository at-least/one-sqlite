import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

@Suite struct SearchTests {
  private func freshDatabaseWithNotesIndex(_ folder: URL) async throws -> SQLiteDatabase {
    let db = try await freshDatabase(folder)
    try await db.write { tx in
      try tx.execute(
        "CREATE TABLE \"notes\" (\"id\" INTEGER PRIMARY KEY, \"title\" TEXT NOT NULL) STRICT")
      try tx.execute(
        "CREATE VIRTUAL TABLE \"notes_fts\" USING fts5(\"title\", content='notes', content_rowid='id', tokenize='unicode61')"
      )
      try tx.execute(
        "CREATE TRIGGER \"notes_added\" AFTER INSERT ON \"notes\" BEGIN INSERT INTO \"notes_fts\" (\"rowid\", \"title\") VALUES (NEW.\"id\", NEW.\"title\"); END"
      )
      try tx.execute(
        "CREATE TRIGGER \"notes_gone\" AFTER DELETE ON \"notes\" BEGIN INSERT INTO \"notes_fts\" (\"notes_fts\", \"rowid\", \"title\") VALUES ('delete', OLD.\"id\", OLD.\"title\"); END"
      )
    }
    return db
  }

  private func found(_ term: String, in db: SQLiteDatabase) async throws -> [String] {
    try await db.read { tx in
      try tx.values(
        "SELECT \"notes\".\"title\" FROM \"notes_fts\" JOIN \"notes\" ON \"notes\".\"id\" = \"notes_fts\".\"rowid\" WHERE \"notes_fts\" MATCH \(term) ORDER BY \"notes\".\"id\""
      )
    }
  }

  @Test func anIndexKeptByTriggersFindsTheRowsThatAreThere() async throws {
    try await withScratch { folder in
      let db = try await freshDatabaseWithNotesIndex(folder)
      try await db.write { tx in
        #expect(try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('Blue whale')") == 1)
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('Café bleu')")
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('A blue boat')")
      }
      #expect(try await found("BLUE", in: db) == ["Blue whale", "A blue boat"])
      #expect(try await found("cafe", in: db) == ["Café bleu"])
      let deleted = try await db.write { tx in
        try tx.execute("DELETE FROM \"notes\" WHERE \"id\" = \(1)")
      }
      #expect(deleted == 1)
      #expect(try await found("blue", in: db) == ["A blue boat"])
    }
  }

  /// `folder` holds the database of `freshDatabase(_:)`.
  private static func wayOfAnIndexThatDoesNotFit(in folder: URL) throws -> String {
    let file = try realPath(folder.appending(path: "test.db"))
    return
      "; a virtual table, as a full-text index is, does not fit the tables that it reads, and the file may be whole or damaged: write nothing to it before you know which. Read PRAGMA integrity_check with tx.values as [String] in db.read. Where each line that it gives is ok, or begins with \"malformed inverted index for FTS5 table\" or with \"fts5: \", the file is whole, and an index alone is wrong: write an FTS5 index anew in db.write with INSERT INTO \"index\" (\"index\") VALUES ('rebuild'), its own name in both places. One with a content= table fits it from then on where triggers on that table pass every INSERT, UPDATE and DELETE on to the index, as https://sqlite.org/fts5.html#external_content_tables shows. One made with content='' keeps no texts and refuses 'rebuild': run INSERT INTO \"index\" (\"index\") VALUES ('delete-all') first, without which the old words are found still, and then write every text into it again, each with the rowid that it had. Where the check gives any other line, or fails, the file is damaged, and a rebuild would write over rows of other tables: write nothing to it. Then, if something emptied, cut or wrote over the file or its -wal while it was open here, or if you do not know, this program may have the rows as long as it runs: while it does, do not end it before a step says so, put no copy at the path, and go by the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database; if nothing did, the file is damaged on its disk: once no program has it open, go by the steps of https://github.com/at-least/one-sqlite#read-the-rows-out-of-a-damaged-file, and make the index again in the file that they end with; the path they call F is `\(file)`, and the path they call L is `\(file)-wal`"
  }
  private static let search: SQL =
    "SELECT \"title\" FROM \"notes_fts\" WHERE \"notes_fts\" MATCH 'blue'"
  private static let check: SQL = "PRAGMA integrity_check"
  /// How the lines of a check begin that speak of a full-text index alone.
  private static let ofAnIndex = ["malformed inverted index for FTS5 table", "fts5: "]
  private static let rebuild: SQL = "INSERT INTO \"notes_fts\" (\"notes_fts\") VALUES ('rebuild')"

  /// The index names a row that is gone from its content= table, beside a table `keep` of 2000 rows.
  private func freshDatabaseWithAnIndexThatDoesNotFit(_ folder: URL) async throws -> SQLiteDatabase
  {
    let db = try await freshDatabaseWithNotesIndex(folder)
    try await db.write { tx in
      try tx.execute("INSERT INTO \"notes\" (\"title\") VALUES ('Blue whale'), ('A blue boat')")
      try tx.execute("DROP TRIGGER \"notes_gone\"")
      try tx.execute("DELETE FROM \"notes\" WHERE \"id\" = 1")
      try tx.execute("CREATE TABLE \"keep\" (\"text\" TEXT NOT NULL) STRICT")
      try tx.execute(
        "WITH RECURSIVE \"c\" (\"n\") AS (SELECT 1 UNION ALL SELECT \"n\" + 1 FROM \"c\" WHERE \"n\" < 2000) INSERT INTO \"keep\" SELECT printf('%0200d', \"n\") FROM \"c\""
      )
    }
    return db
  }

  private func wordsOfTheSearch(in db: SQLiteDatabase) async throws -> String {
    do {
      _ = try await db.read { tx in try tx.rows(Self.search) }
      return "no error"
    } catch let error as SQLiteError { return "\(error)" }
  }

  @Test func anIndexOutOfStepInAWholeFileIsWrittenAnewOnceTheCheckAnswersOk() async throws {
    try await withScratch { folder in
      let db = try await freshDatabaseWithAnIndexThatDoesNotFit(folder)
      let words = try await wordsOfTheSearch(in: db)
      #expect(words.hasPrefix("SQLite failed (267)"))
      #expect(try words.hasSuffix(Self.wayOfAnIndexThatDoesNotFit(in: folder)), "\(words)")
      let answers: [String] = try await db.read { tx in try tx.values(Self.check) }
      #expect(answers == ["ok"])
      try await db.write { tx in try tx.execute(Self.rebuild) }
      let titles: [String] = try await db.read { tx in try tx.values(Self.search) }
      #expect(titles == ["A blue boat"])
      let kept: Int = try await db.read { tx in try tx.oneValue("SELECT count(*) FROM \"keep\"") }
      #expect(kept == 2000)
    }
  }

  /// The query of README's "Watch the files of an open database" before a program's own check, and the check, in one read.
  private static func checkAfterTheQuery(in db: SQLiteDatabase) async throws -> [String] {
    try await db.read { tx in
      _ = try? tx.values("SELECT \"rowid\" FROM \"notes_fts\" LIMIT 1") as [Int]
      return try tx.values(check)
    }
  }

  @Test func theQueryOfREADMEBeforeACheckIsTheOneTestedHere() throws {
    let query = #"_ = try? tx.values("SELECT \"rowid\" FROM \"notes_fts\" LIMIT 1") as [Int]"#
    for file in [packageRoot.appending(path: "README.md").path, #filePath] {
      let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n")
      #expect(
        lines.contains { $0.drop { $0 == " " } == query },
        "\(file) has no line that is `\(query)`: README, under \"Watch the files of an open database\", and checkAfterTheQuery(in:) here are to have the same"
      )
    }
  }

  /// An index, and a write of another connection to it after which a connection that checked it before calls it wrong.
  struct WrittenIndex: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let options: String
    let write: SQL
  }

  /// The check without the query holds what SQLite does. Where a release of it no longer does this, README's sentence on the query goes,
  /// with its line of code: under "Watch the files of an open database", at `await seen.noteDamage(line)`, and with it the loop over
  /// `virtual` in `stopTheWorkAndEnd` there, which runs the query of each full-text index before its `quick_check`.
  @Test(arguments: [
    WrittenIndex(
      testDescription: "its own texts, and one row more", options: "",
      write: "INSERT INTO \"notes_fts\" (\"title\") VALUES ('Red kite')"),
    WrittenIndex(
      testDescription: "the texts of a content= table, and its parts merged",
      options: ", content='notes', content_rowid='id'",
      write: "INSERT INTO \"notes_fts\" (\"notes_fts\") VALUES ('optimize')"),
  ])
  func aSoundIndexThatAnotherConnectionWroteToIsCalledWrongByACheckAloneAndNotAfterTheQuery(
    _ index: WrittenIndex
  ) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in
        try tx.execute(
          "CREATE TABLE \"notes\" (\"id\" INTEGER PRIMARY KEY, \"title\" TEXT NOT NULL) STRICT")
        try tx.execute(
          "CREATE VIRTUAL TABLE \"notes_fts\" USING fts5(\"title\"\(sql: SQL(trusted: index.options)))"
        )
        try tx.execute(
          "CREATE TRIGGER \"notes_added\" AFTER INSERT ON \"notes\" BEGIN INSERT INTO \"notes_fts\" (\"rowid\", \"title\") VALUES (NEW.\"id\", NEW.\"title\"); END"
        )
      }
      // each commit gives the index one part more, which 'optimize' merges
      for title in ["Blue whale", "A blue boat"] {
        try await db.write { tx in
          try tx.execute("INSERT INTO \"notes\" (\"title\") VALUES (\(title))")
        }
      }
      // one reader is left, so that each check is of the same connection
      try await withReadersHeld(db.readerCount - 1, of: db) {
        #expect(try await db.read { tx in try tx.values(Self.check) } == ["ok"])
        try await db.write { tx in try tx.execute(index.write) }
        let alone: [String] = try await db.read { tx in try tx.values(Self.check) }
        #expect(
          alone.contains { line in Self.ofAnIndex.contains { line.hasPrefix($0) } },
          "the check without the query gave \(alone), wanted a line of the index: see what README says of the query, as this test's documentation tells"
        )
        let after = try await Self.checkAfterTheQuery(in: db)
        #expect(after == ["ok"], "the check after the query gave \(after), wanted ok alone")
      }
      #expect(db.damageMet == nil)
    }
  }

  /// An index whose own tables lack something: SQLite answers its search with 267, as it does one whose table lost a row.
  struct BrokenIndex: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let options: String
    let breaking: SQL
    let foundOnceWrittenAnew: [String]
  }

  @Test(arguments: [
    BrokenIndex(
      testDescription: "its own texts, of which one is gone", options: "",
      breaking: "DELETE FROM \"notes_fts_content\" WHERE \"id\" = 1",
      foundOnceWrittenAnew: ["A blue boat"]),
    BrokenIndex(
      testDescription: "its own texts, and its words are gone", options: "",
      breaking: "DELETE FROM \"notes_fts_data\" WHERE \"id\" > 10",
      foundOnceWrittenAnew: ["Blue whale", "A blue boat"]),
    BrokenIndex(
      testDescription: "the texts of a content= table, and its words are gone",
      options: ", content='notes', content_rowid='id'",
      breaking: "DELETE FROM \"notes_fts_data\" WHERE \"id\" > 10",
      foundOnceWrittenAnew: ["Blue whale", "A blue boat"]),
    BrokenIndex(
      testDescription: "its own texts, and all that its words are kept in is gone", options: "",
      breaking: "DELETE FROM \"notes_fts_data\"",
      foundOnceWrittenAnew: ["Blue whale", "A blue boat"]),
    BrokenIndex(
      testDescription: "its own texts, and the list of its segments is gone", options: "",
      breaking: "DELETE FROM \"notes_fts_data\" WHERE \"id\" = 10",
      foundOnceWrittenAnew: ["Blue whale", "A blue boat"]),
  ])
  func anIndexThatIsBrokenInItselfIsNoDamagedFileAndTheWordsMendIt(_ broken: BrokenIndex)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in
        try tx.execute(
          "CREATE TABLE \"notes\" (\"id\" INTEGER PRIMARY KEY, \"title\" TEXT NOT NULL) STRICT")
        try tx.execute("INSERT INTO \"notes\" (\"title\") VALUES ('Blue whale'), ('A blue boat')")
        try tx.execute(
          "CREATE VIRTUAL TABLE \"notes_fts\" USING fts5(\"title\"\(sql: SQL(trusted: broken.options)))"
        )
        try tx.execute(
          "INSERT INTO \"notes_fts\" (rowid, \"title\") SELECT \"id\", \"title\" FROM \"notes\"")
      }
      // the index writes its words into its own tables as the write before this one ends
      try await db.write { tx in try tx.execute(broken.breaking) }
      let words = try await wordsOfTheSearch(in: db)
      #expect(words.hasPrefix("SQLite failed (267)"), "\(words)")
      #expect(try words.hasSuffix(Self.wayOfAnIndexThatDoesNotFit(in: folder)), "\(words)")
      let answers: [String] = try await db.read { tx in try tx.values(Self.check) }
      #expect(
        answers.allSatisfy { line in Self.ofAnIndex.contains { line.hasPrefix($0) } }, "\(answers)")
      for beginning in Self.ofAnIndex {
        #expect(try Self.wayOfAnIndexThatDoesNotFit(in: folder).contains("\"\(beginning)\""))
      }
      let after = try await Self.checkAfterTheQuery(in: db)
      #expect(
        after == answers,
        "the check after the query gave \(after), wanted the lines of the one without it: \(answers)"
      )
      #expect(db.damageMet == nil)
      try await db.write { tx in try tx.execute(Self.rebuild) }
      let titles: [String] = try await db.read { tx in try tx.values(Self.search) }
      #expect(titles == broken.foundOnceWrittenAnew)
      #expect(try await db.read { tx in try tx.values(Self.check) } == ["ok"])
    }
  }

  @Test func anIndexThatKeepsNoTextsFindsNoOldWordOnceItIsEmptiedAndGivenItsTextsAgain()
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let give: SQL = "INSERT INTO \"notes_fts\" (rowid, \"title\") VALUES (1, 'red'), (2, 'green')"
      try await db.write { tx in
        try tx.execute("CREATE VIRTUAL TABLE \"notes_fts\" USING fts5(\"title\", content='')")
        try tx.execute("INSERT INTO \"notes_fts\" (rowid, \"title\") VALUES (1, 'blue')")
      }
      let refused = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in try tx.execute(Self.rebuild) }
      }
      #expect(
        refused?.description.contains("'rebuild' may not be used") == true, "\(refused as Any)")
      func found() async throws -> [Int] {
        try await db.read { tx in
          try tx.values("SELECT rowid FROM \"notes_fts\" WHERE \"notes_fts\" MATCH 'blue'")
        }
      }
      try await db.write { tx in try tx.execute(give) }
      #expect(try await found() == [1], "the old word is found still")
      try await db.write { tx in
        try tx.execute("INSERT INTO \"notes_fts\" (\"notes_fts\") VALUES ('delete-all')")
        try tx.execute(give)
      }
      #expect(try await found() == [])
    }
  }

  /// The list of the file's free pages names pages of `keep`, which the next write that needs a page is given.
  private func damaged(_ folder: URL) async throws -> SQLiteDatabase {
    let db = try await freshDatabaseWithAnIndexThatDoesNotFit(folder)
    let (size, keep): (Int, Int) = try await db.write { tx in
      // notes that the index was not told of: written anew it has more pages than now
      try tx.execute("DROP TRIGGER \"notes_added\"")
      try tx.execute(
        "WITH RECURSIVE \"c\" (\"n\") AS (SELECT 1 UNION ALL SELECT \"n\" + 1 FROM \"c\" WHERE \"n\" < 3000) INSERT INTO \"notes\" (\"title\") SELECT printf('word%d other%d', \"n\", \"n\" * 7) FROM \"c\""
      )
      try tx.execute("CREATE TABLE \"gone\" (\"b\" BLOB) STRICT")
      try tx.execute("INSERT INTO \"gone\" VALUES (zeroblob(3000))")
      try tx.execute("DROP TABLE \"gone\"")
      return (
        try tx.oneValue("PRAGMA page_size"),
        try tx.oneValue("SELECT \"rootpage\" FROM sqlite_schema WHERE \"name\" = 'keep'")
      )
    }
    try await db.closeWithEveryFileThere()
    let path = folder.appending(path: "test.db")
    var file = try Data(contentsOf: path)
    func number(at offset: Int, bytes: Int = 4) -> Int {
      file[offset..<offset + bytes].reduce(0) { $0 << 8 | Int($1) }
    }
    func put(_ number: Int, at offset: Int) {
      for n in 0..<4 { file[offset + n] = UInt8(truncatingIfNeeded: number >> (24 - 8 * n)) }
    }
    // https://sqlite.org/fileformat2.html: the header has the first trunk page of the list at 32 and the count of free pages
    // at 36, a trunk page the count of the pages that it names at 4 and then their numbers
    let trunk = (number(at: 32) - 1) * size
    let root = (keep - 1) * size
    try #require(trunk > 0, "a page that the dropped table left free")
    try #require(
      file[root] == 5, "the root of keep is an interior page, whose cells name its leaves")
    let leaves = (0..<20).map { cell in
      number(at: root + number(at: root + 12 + 2 * cell, bytes: 2))
    }
    put(0, at: trunk)
    put(leaves.count, at: trunk + 4)
    for (n, leaf) in leaves.enumerated() { put(leaf, at: trunk + 8 + 4 * n) }
    put(leaves.count + 1, at: 36)
    try file.write(to: path)
    return try SQLiteDatabase(path: path.path, file: .mustExist)
  }

  @Test func anIndexOutOfStepInADamagedFileIsToldByTheCheckBeforeAnythingIsWritten() async throws {
    try await withScratch { folder in
      let db = try await damaged(folder)
      let words = try await wordsOfTheSearch(in: db)
      #expect(words.hasPrefix("SQLite failed (267)"))
      #expect(try words.hasSuffix(Self.wayOfAnIndexThatDoesNotFit(in: folder)), "\(words)")
      let answers: [String] = try await db.read { tx in try tx.values(Self.check) }
      #expect(answers != ["ok"])
      #expect(answers.contains { $0.contains("2nd reference to page") }, "\(answers)")
      func countKept() async throws -> Int {
        try await db.read { tx in try tx.oneValue("SELECT count(*) FROM \"keep\"") }
      }
      #expect(try await countKept() == 2000, "every row can be read still, for .recover too")
      // what the words keep the reader from: SQLite answers it with no error
      try await db.write { tx in try tx.execute(Self.rebuild) }
      let left = try? await countKept()
      #expect(
        left != 2000,
        "the rebuild wrote over no page of keep: this file is not the one the words are for")
    }
  }

  @Test func totalChangesCountsTheRowsOfTheIndexsOwnTables() async throws {
    try await withScratch { folder in
      let db = try await freshDatabaseWithNotesIndex(folder)
      func totalChanges() async throws -> Int64 {
        try await db.write { tx in try tx.oneValue("SELECT total_changes()") }
      }
      let before = try await totalChanges()
      try await db.write { tx in
        _ = try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('Blue whale')")
      }
      let changed = try await totalChanges() - before
      #expect(changed > 2, "one note and its index entry changed \(changed) rows, want more")
    }
  }

  @Test(arguments: [false, true])
  func aDeletedRowsWordsLeaveTheFileOnceTheIndexIsToldToDeleteSecurely(_ secure: Bool)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabaseWithNotesIndex(folder)
      try await db.write { tx in
        if secure {
          try tx.execute(
            "INSERT INTO \"notes_fts\" (\"notes_fts\", \"rank\") VALUES ('secure-delete', 1)")
        }
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('zyxwvutsrq')")
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('stays')")
      }
      try await db.write { tx in try tx.execute("DELETE FROM \"notes\" WHERE \"id\" = \(1)") }
      try await db.closeWithEveryFileThere()
      let file = try Data(contentsOf: folder.appending(path: "test.db"))
      let holdsIt = file.range(of: Data("zyxwvutsrq".utf8)) != nil
      #expect(holdsIt != secure, "the file holds the deleted word: \(holdsIt)")
    }
  }

  @Test func aWordRemovedBeforeTheIndexWasToldLeavesTheFileWithAnOptimizeAndTheLogEmptied()
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabaseWithNotesIndex(folder)
      try await db.write { tx in
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('zyxwvutsrq')")
        try tx.insert("INSERT INTO \"notes\" (\"title\") VALUES ('stays')")
      }
      try await db.write { tx in try tx.execute("DELETE FROM \"notes\" WHERE \"id\" = 1") }
      try await db.write { tx in
        try tx.execute(
          "INSERT INTO \"notes_fts\" (\"notes_fts\", \"rank\") VALUES ('secure-delete', 1)")
      }
      try await db.emptyWriteAheadLog()
      let told = try filesHolding(
        "zyxwvutsrq", ofDatabaseAt: folder.appending(path: "test.db").path)
      #expect(told == ["test.db"], "once the index is told, the removed word is in \(told)")
      try await db.write { tx in
        try tx.execute("INSERT INTO \"notes_fts\" (\"notes_fts\") VALUES ('optimize')")
      }
      try await db.emptyWriteAheadLog()
      let optimized = try filesHolding(
        "zyxwvutsrq", ofDatabaseAt: folder.appending(path: "test.db").path)
      #expect(optimized == [], "after the optimize the removed word is in \(optimized)")
      #expect(try await found("stays", in: db) == ["stays"])
      try await db.closeWithEveryFileThere()
    }
  }

  @Test func anEmptyFileHoldsNoText() async throws {
    try await withScratch { folder in
      let file = folder.appending(path: "test.db")
      try Data().write(to: file)
      #expect(try filesHolding("words to look for", ofDatabaseAt: file.path) == [])
    }
  }
}
