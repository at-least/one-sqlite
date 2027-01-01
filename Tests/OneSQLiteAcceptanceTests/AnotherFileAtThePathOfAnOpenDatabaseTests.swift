import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// A program that has a database open, and opens a second one at the same path once another file was moved there. SQLite tells files apart by
/// their numbers, and a process is told of no lock of its own, so by itself it takes what is beside the path for a killed program's.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct AnotherFileAtThePathOfAnOpenDatabaseTests {
  /// What of the first database is still beside the path as the second one is opened.
  enum Left: String, CaseIterable, CustomTestStringConvertible {
    case both = "its log and its -shm file"
    case log = "its log alone"
    case sharedMemory = "its -shm file alone"

    var testDescription: String { rawValue }

    /// Of the files beside the path, which went with the database's own.
    var taken: [String] {
      switch self {
      case .both: []
      case .log: ["-shm"]
      case .sharedMemory: ["-wal"]
      }
    }
  }

  /// 1 to 300 in the file, and 301 to 310 in the log alone.
  private static let rowsOfTheFirst = (1...310).map(Int64.init)
  private static let rowsOfTheOther = (1001...1003).map(Int64.init)

  private func first(in folder: URL) async throws -> SQLiteDatabase {
    let db = try await freshDatabase(folder)
    try await db.write { tx in
      for x in 1...300 { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
    }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in
      for x in 301...310 { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
    }
    return db
  }

  /// Closed, and in WAL, as another program of this package leaves it.
  private func makeTheOther(in folder: URL) async throws {
    let db = try SQLiteDatabase(path: folder.appending(path: "other.db").path, file: .mustBeNew)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
      for x in Self.rowsOfTheOther { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
    }
    try await db.closeWithEveryFileThere()
  }

  /// By another process each time: this one would lose its locks on a file that it opens and closes besides SQLite.
  private func contents(in folder: URL) async throws -> String {
    try await shell("for f in test.db test.db-wal moved.db*; do cksum \"$f\"; done", in: folder)
  }

  @Test(arguments: Left.allCases)
  func anOpenBesideTheLogOfAnOpenDatabaseIsRefusedAndTakesNoRowOfEither(_ left: Left) async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      try await makeTheOther(in: folder)
      for end in [""] + left.taken {
        _ = try await shell("mv test.db\(end) moved.db\(end)", in: folder)
      }
      _ = try await shell("mv other.db test.db; touch test.db-wal", in: folder)
      let before = try await contents(in: folder)
      let path = folder.appending(path: "test.db").path

      var refusal: SQLiteError?
      do throws(SQLiteError) {
        let second = try SQLiteDatabase(path: path, file: .mustExist)
        // what a program does with it that has no reason to think of the first
        _ = await second.close()
      } catch { refusal = error }

      #expect(try await contents(in: folder) == before)
      let rescued: [Int64] = try await db.readToRescueRows { tx in
        try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
      }
      #expect(rescued == Self.rowsOfTheFirst)
      let log = left == .sharedMemory ? "moved.db-wal" : "test.db-wal"
      _ = try await shell(
        "cp moved.db first.db; cp \(log) first.db-wal; cp test.db second.db", in: folder)
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "first.db").path) == Self.rowsOfTheFirst
      )
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "second.db").path)
          == Self.rowsOfTheOther)
      guard case .filesAreLost(let met, .open, let logOfTheFirst) = refusal else {
        Issue.record("the open was not refused by the loss of the first: \(refusal as Any)")
        return
      }
      let taken: [SQLiteLostFile] = left.taken.map { end in
        end == "-wal"
          ? SQLiteLostFile(.log, path: path + end, loss: .replaced)
          : SQLiteLostFile(.sharedMemory, path: path + end, loss: .missing)
      }
      #expect(
        met.looks == [
          SQLiteLookForLostFiles(
            lost: [SQLiteLostFile(.database, path: path, loss: .replaced)] + taken, notAnswered: [])
        ])
      #expect(logOfTheFirst == path + "-wal")
      #expect(refusal?.openAgain == .notBeforeTheSteps)
      await db.closeGivingUpLostFiles()
    }
  }

  private func add(_ x: Int64, to db: SQLiteDatabase) async throws {
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
  }

  /// No loss: the log beside the path is of the very file that is there.
  @Test func twoDatabasesOnOneFileEachWriteIntoItsLogAndNoRowIsLost() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      let path = folder.appending(path: "test.db").path
      let second = try SQLiteDatabase(path: path, file: .madeIfMissing)
      try await add(311, to: second)
      try await add(312, to: db)
      try await second.closeWithEveryFileThere()
      try await add(313, to: db)
      try await db.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: path) == Array(1...313))
    }
  }

  /// All that the first one has went with its file, so nothing of it is beside the path. SQLite makes the other one's log and `-shm` file there.
  @Test func aDatabaseThatIsAtThePathWithNoFileOfTheFirstBesideItIsOpenedAndEachHasItsRows()
    async throws
  {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      try await makeTheOther(in: folder)
      _ = try await shell(
        "for end in '' -wal -shm; do mv test.db$end moved.db$end; done; mv other.db test.db",
        in: folder)
      let path = folder.appending(path: "test.db").path
      let second = try SQLiteDatabase(path: path, file: .mustExist)
      try await add(1004, to: second)
      // the file is the other one's now, and its log is as well
      let third = try SQLiteDatabase(path: path, file: .mustExist)
      try await add(1005, to: third)
      let rescued: [Int64] = try await db.readToRescueRows { tx in
        try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
      }
      #expect(rescued == Self.rowsOfTheFirst)
      await db.closeGivingUpLostFiles()
      try await third.closeWithEveryFileThere()
      try await second.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: path) == Self.rowsOfTheOther + [1004, 1005])
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "moved.db").path)
          == Self.rowsOfTheFirst)
    }
  }

  /// A file made there would stand where the lost one was, and with it a copy that the open database writes can lack rows.
  @Test(arguments: [SQLiteFile.mustBeNew, .madeIfMissing])
  func noFileIsMadeBesideTheSharedMemoryOfAnOpenDatabase(_ file: SQLiteFile) async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      _ = try await shell("mv test.db moved.db; mv test.db-wal moved.db-wal", in: folder)
      let path = folder.appending(path: "test.db").path
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: file)
      }
      if case .filesAreLost(let met, .open, _) = refusal {
        #expect(met.looks.flatMap(\.lost).map(\.kind) == [.database, .log])
      } else {
        Issue.record("the open was not refused by the loss of the first: \(refusal as Any)")
      }
      #expect(try await shell("ls", in: folder) == "moved.db\nmoved.db-wal\ntest.db-shm\n")
      let rescued: [Int64] = try await db.readToRescueRows { tx in
        try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
      }
      #expect(rescued == Self.rowsOfTheFirst)
      await db.closeGivingUpLostFiles()
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "moved.db").path)
          == Self.rowsOfTheFirst)
    }
  }

  /// No file is to be made where something is, and the link is that, whatever it leads to. The path itself says what is wrong with it first.
  @Test func aNewFileAtALinkToTheLostFileOfAnOpenDatabaseIsRefusedAsOneWhereSomethingIs()
    async throws
  {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      _ = try await shell(
        "mv test.db moved.db; mv test.db-wal moved.db-wal; ln -s test.db link.db", in: folder)
      let link = folder.appending(path: "link.db").path
      #expect(throws: SQLiteError.fileExists(path: link)) {
        _ = try SQLiteDatabase(path: link, file: .mustBeNew)
      }
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: link, file: .madeIfMissing)
      }
      if case .filesAreLost(_, .open, _) = refusal {
      } else {
        Issue.record("the open was not refused by the loss of the first: \(refusal as Any)")
      }
      #expect(
        try await shell("ls", in: folder) == "link.db\nmoved.db\nmoved.db-wal\ntest.db-shm\n")
      await db.closeGivingUpLostFiles()
    }
  }

  /// SQLite opens an empty file as a database without a page, and cuts the `-shm` file beside it.
  @Test func anEmptyFileBesideTheSharedMemoryOfAnOpenDatabaseIsNoNewDatabase() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      _ = try await shell(
        "mv test.db moved.db; mv test.db-wal moved.db-wal; : > test.db", in: folder)
      let before = try await shell("cksum test.db* moved.db*", in: folder)
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: folder.appending(path: "test.db").path, file: .madeIfMissing)
      }
      if case .filesAreLost(_, .open, _) = refusal {
      } else {
        Issue.record("the open was not refused by the loss of the first: \(refusal as Any)")
      }
      #expect(try await shell("cksum test.db* moved.db*", in: folder) == before)
      let rescued: [Int64] = try await db.readToRescueRows { tx in
        try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
      }
      #expect(rescued == Self.rowsOfTheFirst)
      await db.closeGivingUpLostFiles()
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "moved.db").path)
          == Self.rowsOfTheFirst)
    }
  }

  /// The first one has lost no file, so the error is not of a loss, and says where that one is.
  @Test(arguments: ["ln", "ln -s"])
  func aFileBesideASecondNameOfTheLogOfAnOpenDatabaseIsNotOpened(_ link: String) async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      try await makeTheOther(in: folder)
      _ = try await shell("\(link) test.db-wal other.db-wal", in: folder)
      let before = try await shell("cksum test.db test.db-wal other.db", in: folder)
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: folder.appending(path: "other.db").path, file: .mustExist)
      }
      if case .cannotOpen(_, _, let failure) = refusal {
        #expect(refusal?.openAgain == .notBeforeSomethingIsMended)
        #expect(failure.message.contains("`\(folder.appending(path: "test.db").path)`"))
      } else {
        Issue.record("the open threw \(refusal as Any), want SQLiteError.cannotOpen")
      }
      #expect(try await shell("cksum test.db test.db-wal other.db", in: folder) == before)
      try await add(311, to: db)
      try await db.closeWithEveryFileThere()
      _ = try await shell("rm -f other.db-wal", in: folder)
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "test.db").path)
          == Self.rowsOfTheFirst + [311])
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "other.db").path)
          == Self.rowsOfTheOther)
    }
  }

  /// The log has no row as it goes, and no later open could put the two together: the row that the first one writes next would be in its deleted log
  /// alone, and the second one's in the new log at the path.
  @Test func theFileOfAnOpenDatabaseWhoseLogWasDeletedIsNotOpenedASecondTime() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      try await db.emptyWriteAheadLog()
      _ = try await shell("rm test.db-wal", in: folder)
      let path = folder.appending(path: "test.db").path
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustExist)
      }
      #expect(
        refusal
          == .filesAreLost(
            SQLiteLossMet(looks: [
              SQLiteLookForLostFiles(
                lost: [SQLiteLostFile(.log, path: path + "-wal", loss: .missing)], notAnswered: [])
            ]), step: .open, log: path + "-wal"))
      #expect(try await shell("ls", in: folder) == "test.db\ntest.db-shm\n", "no log is made")
      await db.closeGivingUpLostFiles()
      let after = try SQLiteDatabase(path: path, file: .mustExist)
      try await add(311, to: after)
      try await after.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: path) == Array(1...311))
    }
  }

  /// What stands at the path of the deleted log of an open database as its file is opened a second time.
  enum InPlaceOfTheLog: String, CaseIterable, CustomTestStringConvertible {
    case nothing
    case emptyFileThatMayOnlyBeRead = "an empty file that may only be read"
    case folder = "a folder"
    case linkToNowhere = "a link to nowhere"
    case linkToAFile = "a link to a file"
    /// Page 1 is in the deleted log, and SQLite takes what stands here at its place for it.
    case longerFile = "another file, longer than the log"

    var testDescription: String { rawValue }

    var command: String {
      switch self {
      case .nothing: ":"
      case .emptyFileThatMayOnlyBeRead: "touch test.db-wal; chmod 444 test.db-wal"
      case .folder: "mkdir test.db-wal"
      case .linkToNowhere: "ln -s nowhere test.db-wal"
      case .linkToAFile: "cp test.db other; ln -s other test.db-wal"
      case .longerFile: "head -c 1000000 /dev/zero > test.db-wal"
      }
    }

    var loss: SQLiteLostFile.Loss { self == .nothing ? .missing : .replaced }
  }

  /// SQLite gives an empty log the permissions of the database, and has words of its own for each of the others, whose way out is to move or mend
  /// what is there: none of them says that the open database may be the last to have the rows.
  @Test(arguments: InPlaceOfTheLog.allCases, [false, true])
  func whateverStandsAtThePathOfTheDeletedLogOfAnOpenDatabaseIsLeftAsItIsAndTheOpenSaysTheLoss(
    _ there: InPlaceOfTheLog, _ hadTheLogRows: Bool
  ) async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      if hadTheLogRows {
        // a new table is on page 1, which is in the log by this
        try await db.write { tx in
          try tx.execute("CREATE TABLE \"u\" (\"x\" INTEGER NOT NULL) STRICT")
        }
      } else {
        try await db.emptyWriteAheadLog()
      }
      _ = try await shell("rm test.db-wal; \(there.command)", in: folder)
      let look =
        "ls -ln | awk '{ print $1, $5, $9, $10, $11 }'; cksum test.db; if [ -f test.db-wal ]; then cksum test.db-wal; fi"
      let before = try await shell(look, in: folder)
      let path = folder.appending(path: "test.db").path
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustExist)
      }
      #expect(try await shell(look, in: folder) == before)
      #expect(
        refusal
          == .filesAreLost(
            SQLiteLossMet(looks: [
              SQLiteLookForLostFiles(
                lost: [SQLiteLostFile(.log, path: path + "-wal", loss: there.loss)], notAnswered: []
              )
            ]), step: .open, log: path + "-wal"))
      #expect(refusal?.openAgain == .notBeforeTheSteps)
      #expect(
        refusal?.addressOfTheSteps?.hasSuffix("#watch-the-files-of-an-open-database") == true)
      let rescued: [Int64] = try await db.readToRescueRows { tx in
        try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
      }
      #expect(rescued == Self.rowsOfTheFirst)
      await db.closeGivingUpLostFiles()
    }
  }

  /// SQLite looks for a log beside the name that it is given, and finds none.
  @Test(arguments: ["ln test.db other.db", "mv test.db other.db"])
  func theFileOfAnOpenDatabaseIsNotOpenedByAnotherNameWithoutItsLog(_ command: String) async throws
  {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let db = try await first(in: folder)
      try await db.emptyWriteAheadLog()
      _ = try await shell(command, in: folder)
      let before = try await shell("ls", in: folder)
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: folder.appending(path: "other.db").path, file: .mustExist)
      }
      #expect(try await shell("ls", in: folder) == before, "no log is made there")
      switch refusal {
      case .cannotOpen(_, _, let failure) where command.hasPrefix("ln"):
        #expect(refusal?.openAgain == .notBeforeSomethingIsMended)
        #expect(
          failure.message.contains("this process has the file open already, by another name of it"))
        #expect(
          failure.message.contains("open at `\(folder.appending(path: "test.db").path)`"))
      case .filesAreLost(let met, .open, _) where command.hasPrefix("mv"):
        #expect(met.looks.flatMap(\.lost).map(\.kind) == [.database])
      default: Issue.record("the open threw \(refusal as Any)")
      }
      if command.hasPrefix("mv") { _ = try await shell("mv other.db test.db", in: folder) }
      try await add(311, to: db)
      try await db.closeWithEveryFileThere()
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "test.db").path) == Array(1...311))
    }
  }

  /// No call reaches the first one any more, and its files are open until the process ends, with rows that the path does not have.
  @Test func thePathOfADatabaseThatWasLetGoAfterALossIsNotOpened() async throws {
    try await withScratch { folder in
      let folder = URL(filePath: try realPath(folder))
      let path = folder.appending(path: "test.db").path
      try await makeTheOther(in: folder)
      do {
        let db = try await first(in: folder)
        _ = try await shell("mv test.db moved.db; mv other.db test.db", in: folder)
        _ = try await db.lostFiles()
      }
      let before = try await contents(in: folder)
      // it waits for the end of each that was let go before
      #expect(await whyDatabasesStayOpen(at: path).count == 1)
      let refusal = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustExist)
      }
      if case .filesAreLost(_, .open, let log) = refusal {
        #expect(log == path + "-wal")
        #expect(refusal?.description.contains("also where no call reaches it any more") == true)
      } else {
        Issue.record("the open was not refused by the loss of the first: \(refusal as Any)")
      }
      #expect(try await contents(in: folder) == before)
      _ = try await shell("cp moved.db first.db; cp test.db-wal first.db-wal", in: folder)
      #expect(
        try await rows(ofDatabaseAt: folder.appending(path: "first.db").path) == Self.rowsOfTheFirst
      )
    }
  }
}
