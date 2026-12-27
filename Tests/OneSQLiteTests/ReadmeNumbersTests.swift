import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// The numbers that README says and the code or the manifest has. The wait of an open that names none is not among them, as README does not say
/// it.
@Suite struct ReadmeNumbersTests {
  private static let words = [
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
  ]
  private static let ordinals = [
    "zeroth", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth",
    "tenth",
  ]

  /// Its lines joined, as a sentence goes on over several.
  private func readme() throws -> String {
    try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// How long SQLite tries for the log's index before it answers SQLITE_PROTOCOL: the sum of the pauses that `walTryBeginRead`
  /// makes, by the two lines of the SQLite carried that say them.
  private func secondsOfSQLitesOwnTries() throws -> Double {
    let sqlite = try String(
      contentsOf: packageRoot.appending(path: "Sources/CSQLite/sqlite3.c"), encoding: .utf8)
    let limit = try #require(
      sqlite.firstMatch(of: /#define WAL_RETRY_PROTOCOL_LIMIT (\d+)/).flatMap { Int($0.1) },
      "sqlite3.c has no WAL_RETRY_PROTOCOL_LIMIT: look at how its walTryBeginRead ends its tries now"
    )
    let pause = try #require(
      sqlite.firstMatch(of: /if\( \*pCnt>=10 \) nDelay = \(cnt-9\)\*\(cnt-9\)\*(\d+);/)
        .flatMap { Int($0.1) },
      "sqlite3.c has other pauses between the tries of walTryBeginRead: count the seconds by them here"
    )
    return Double((10...limit).reduce(0) { $0 + ($1 - 9) * ($1 - 9) * pause }) / 1_000_000
  }

  /// The versions of macOS and iOS that Package.swift names, without a ".0".
  private func platforms() throws -> (macOS: String, iOS: String) {
    let manifest = try String(
      contentsOf: packageRoot.appending(path: "Package.swift"), encoding: .utf8)
    let said = try #require(
      manifest.firstMatch(of: /platforms: \[\.macOS\("([0-9.]+)"\), \.iOS\("([0-9.]+)"\)\]/),
      "Package.swift names its platforms in another form: read them here as it has them now")
    let short = { (version: Substring) in String(version).replacing(/\.0$/, with: "") }
    return (short(said.1), short(said.2))
  }

  /// After how many pages of the log a connection of the package copies it into the file: SQLite's own number, SQLITE_DEFAULT_WAL_AUTOCHECKPOINT,
  /// as a connection answers it, so that a pragma or a flag of the build that sets another counts too.
  private func pagesAtWhichTheLogIsCopied() async throws -> Int {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let pages = try await db.write { tx in try tx.oneValue("PRAGMA wal_autocheckpoint") as Int }
      try await db.closeWithEveryFileThere()
      return pages
    }
  }

  @Test func eachNumberThatREADMESaysIsTheOneTheCodeHas() async throws {
    let readme = try readme()
    let readers = SQLiteDatabase.readersOfEachOpen
    let seconds = try secondsOfSQLitesOwnTries()
    let pages = try await pagesAtWhichTheLogIsCopied()
    let longestPause = try #require(BusyWait.pauseMilliseconds.max())
    let pausesOfASecond = 1000 / Int(longestPause)
    // a wait that is given up ends with the pause under way
    let pause =
      Self.ordinals.indices.contains(pausesOfASecond)
      ? "a \(Self.ordinals[pausesOfASecond]) of a second" : "\(longestPause) milliseconds"
    let ofThePause = [
      "once that one is cancelled, the wait ends within about \(pause),",
      "for another program's lock lets go of that wait within about \(pause),",
      "ends before the write has let go of its wait for a lock, about \(pause) later,",
    ].map { ($0, "BusyWait.pauseMilliseconds, whose longest is \(longestPause)") }
    let number = Self.words[readers]
    let ofTheReaders = [
      "one file, one writer connection and \(number) readers",
      "wait for the writer, or for one of the \(number) readers: none is refused",
      "\(number.capitalized) reads run side by side (`db.readerCount`), and a \(Self.ordinals[1 + readers]) waits for one of them.",
      "It waits where all \(number) readers have a read under way.",
      "Past it a read still waiting for one of the \(number) readers, or for another program's lock",
      "ask each of the \(number) readers too,",
      "as all \(number) were asked then.",
      "does not prove that all \(number) were asked:",
    ].map { ($0, "SQLiteDatabase.readersOfEachOpen") }
    let platforms = try platforms()
    let sentences =
      ofTheReaders + ofThePause + [
        (
          "Once the log has \(pages) pages each write lasts longer too",
          "SQLITE_DEFAULT_WAL_AUTOCHECKPOINT of sqlite3.c, as a connection of the package answers it"
        ),
        (
          "It runs on macOS \(platforms.macOS), iOS \(platforms.iOS) and later",
          "platforms of Package.swift"
        ),
        (
          "within \(WordsInALogThatCutsThemTests.bound) bytes of UTF-8 where the path that the program gave has no more than \(WordsInALogThatCutsThemTests.lengthOfThePath).",
          "bound and lengthOfThePath of WordsInALogThatCutsThemTests"
        ),
        (
          "has the link, within the same \(WordsInALogThatCutsThemTests.bound) bytes",
          "WordsInALogThatCutsThemTests.bound"
        ),
        (
          "gives no thread for one of the \(Self.words[1 + readers]) throws",
          "SQLiteDatabase.readersOfEachOpen and the writer"
        ),
        ("up to \(Connection.keptLimit) on each connection", "Connection.keptLimit"),
        (
          "the permissions SQLite gives it, 0\(String(Connection.permissionsOfANewFile, radix: 8)) less the process's umask",
          "Connection.permissionsOfANewFile"
        ),
        (
          "SQLite tries for some \(Self.words[Int(seconds.rounded())]) seconds",
          "walTryBeginRead of sqlite3.c, whose pauses are \(seconds) s together"
        ),
      ]
    let sqlite = try String(
      contentsOf: packageRoot.appending(path: "Sources/CSQLite/sqlite3.c"), encoding: .utf8)
    #expect(
      sqlite.contains(
        "# define SQLITE_DEFAULT_FILE_PERMISSIONS 0\(String(Connection.permissionsOfANewFile, radix: 8))\n"
      ),
      "SQLite gives a file it makes other permissions than Connection.permissionsOfANewFile")
    for (sentence, constant) in sentences {
      // apart, as the test's words would hold all of README
      let isSaid = readme.contains(sentence)
      #expect(
        isSaid,
        "README does not say \"\(sentence)\", whose number is that of \(constant): correct README's number, or the sentence here where README has other words for it"
      )
    }
    // and in a sentence that is not among those above
    for said in readme.matches(of: /(\w+) readers/).map({ $0.1.lowercased() })
    where Self.words.contains(said) || Int(said) != nil {
      #expect(
        said == Self.words[readers],
        "README says \"\(said) readers\", and SQLiteDatabase.readersOfEachOpen is \(readers)")
    }
  }

  /// The first and the last millisecond of the years that README names are stored, and one past each end is refused.
  @Test func theYearsOfADateThatREADMENamesAreTheOnesThatAreStored() async throws {
    let said = try #require(
      try readme().firstMatch(of: /`Date` lies outside the years (\d+) to (\d+)/),
      "README does not say \"an interpolated `Date` lies outside the years … to …\": correct README, or the pattern here where it has other words for it"
    )
    let (first, last) = (try #require(Int(said.1)), try #require(Int(said.2)))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    func start(of year: Int) throws -> Date {
      try #require(calendar.date(from: DateComponents(year: year, month: 1, day: 1)))
    }
    let (from, pastTheEnd) = (try start(of: first), try start(of: last + 1))
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.read { tx in
        for (date, stored) in [
          (from, "\(first)-01-01 00:00:00.000"), (pastTheEnd - 0.001, "\(last)-12-31 23:59:59.999"),
        ] {
          let text: String = try tx.oneValue("SELECT \(date)")
          #expect(text == stored)
        }
        for date in [from - 0.001, pastTheEnd] {
          let sql: SQL = "SELECT \(date)"
          #expect(throws: SQLiteError.dateOutOfRange(date, sql: sql.text, valueNumber: 1)) {
            _ = try tx.oneValue(sql) as String
          }
        }
      }
      try await db.closeWithEveryFileThere()
    }
  }
}
