import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// What `db.lossMet` has after looks that named these files, one list for each look, and in which the system answered of every file.
func lossMet(afterLooksThatNamed lost: [SQLiteLostFile]...) -> SQLiteLossMet {
  SQLiteLossMet(looks: lost.map { SQLiteLookForLostFiles(lost: $0, notAnswered: []) })
}

/// A file that was lost and is at its path again can hold what another program wrote while it was away: a database that has once seen the loss
/// copies nothing over that, and keeps its log, until a person says that nothing was lost.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct LossMetTests {
  /// Row 1 in the file and row 2 in the log alone.
  private func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let db = try await freshDatabase(folder)
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
    try await db.emptyWriteAheadLog()
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
    return (db, try realPath(folder) + "/test.db")
  }

  private func atThePath(_ path: String) -> [Data?] {
    ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// What was away while another program wrote.
    enum Away: String, CaseIterable, CustomTestStringConvertible {
      case theFile = "the file was moved away, and another program wrote into it there"
      case theLog =
        "the log and the -shm file were moved away, and another program wrote at the path"
      var testDescription: String { rawValue }
    }

    /// Which look saw the loss.
    enum Look: String, CaseIterable, CustomTestStringConvertible {
      case ofTheDatabase = "db.lostFiles()"
      case inARead = "tx.lostFiles() in a read whose caller was cancelled before it returned"
      case inAWrite = "tx.lostFiles() in a write whose caller was cancelled before it returned"
      var testDescription: String { rawValue }

      func runs(on db: SQLiteDatabase) async throws {
        try await withHolds { holds in
          let looked = holds.latch()
          let look: Task<Void, any Error>
          switch self {
          case .ofTheDatabase:
            try #require(try await db.lostFiles() != [])
            return
          case .inARead:
            look = holds.task {
              try await db.read { tx in
                _ = try tx.lostFiles()
                try looked.hold()
              }
            }
          case .inAWrite:
            look = holds.task {
              try await db.write { tx in
                _ = try tx.lostFiles()
                try looked.hold()
              }
            }
          }
          try await looked.waitEntered()
          look.cancel()
          looked.release()
          _ = await look.result
        }
      }
    }

    /// What `sqlite3`, another program, ran on the database at `path`.
    private func anotherProgram(runs sql: String, at path: String) async throws {
      let ended = try await onAThreadOfItsOwn {
        try Child(
          try productsFolder().appending(path: "sqlite3").path, arguments: [path, sql],
          joiningErrors: true
        ).toItsEnd(within: patience, awaiting: "the end of sqlite3")
      }
      try #require(ended.status == 0, "sqlite3 printed \(ended.printed)")
    }

    /// The files go, `look` is made, another program writes row 3 into the file and copies it there out of a log of its own, and they are put
    /// back. What `db.lossMet` is to have once a look has found them again.
    private func loseAndPutBack(
      _ away: Away, _ path: String, of db: SQLiteDatabase, seenBy look: Look
    ) async throws -> SQLiteLossMet {
      let files = FileManager.default
      let folder = path + ".away"
      try files.createDirectory(atPath: folder, withIntermediateDirectories: false)
      let ends = away == .theFile ? [""] : ["-wal", "-shm"]
      for end in ends { try files.moveItem(atPath: path + end, toPath: folder + "/test.db" + end) }
      try await look.runs(on: db)
      let lost =
        switch away {
        case .theFile: [SQLiteLostFile(.database, path: path, loss: .missing)]
        case .theLog:
          [
            SQLiteLostFile(.log, path: path + "-wal", loss: .missing),
            SQLiteLostFile(.sharedMemory, path: path + "-shm", loss: .missing),
          ]
        }
      try #require(db.lossMet == lossMet(afterLooksThatNamed: lost))
      try await anotherProgram(
        runs: "INSERT INTO \"t\" (\"x\") VALUES (3); PRAGMA wal_checkpoint(TRUNCATE)",
        at: away == .theFile ? folder + "/test.db" : path)
      for end in ends where files.fileExists(atPath: path + end) {
        try files.removeItem(atPath: path + end)
      }
      for end in ends { try files.moveItem(atPath: folder + "/test.db" + end, toPath: path + end) }
      return lossMet(afterLooksThatNamed: lost, [])
    }

    @Test(arguments: Away.allCases, Look.allCases)
    func theLogIsNotEmptiedOverWhatAnotherProgramWroteWhileAFileWasAway(
      _ away: Away, _ look: Look
    ) async throws {
      try await withScratch { folder in
        let (db, path) = try await database(folder)
        let met = try await loseAndPutBack(away, path, of: db, seenBy: look)
        let there = atThePath(path)
        await #expect(
          throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
        ) {
          try await db.emptyWriteAheadLog()
        }
        #expect(atThePath(path) == there)
        #expect(db.lossMet == met)
        await db.closeGivingUpLostFiles()
        #expect(atThePath(path) == there)
        #expect(db.lossMet == met, "after the close too")
      }
    }

    @Test(arguments: Away.allCases, Look.allCases)
    func aCloseCopiesNothingOverWhatAnotherProgramWroteWhileAFileWasAway(
      _ away: Away, _ look: Look
    ) async throws {
      try await withScratch { folder in
        let (db, path) = try await database(folder)
        let met = try await loseAndPutBack(away, path, of: db, seenBy: look)
        let there = atThePath(path)
        #expect(await db.close() == .stillOpen(lossMet: met))
        #expect(atThePath(path) == there)
        await db.closeGivingUpLostFiles()
        #expect(atThePath(path) == there)
      }
    }

    @Test(arguments: Away.allCases, Look.allCases)
    func nothingIsWrittenOverOrBehindWhatTheLogHasOnceAFileWasAway(_ away: Away, _ look: Look)
      async throws
    {
      try await withScratch { folder in
        let (db, path) = try await database(folder)
        // from here on the whole log is in the file, by which a write begins it anew
        try await anotherProgram(runs: "PRAGMA wal_checkpoint(PASSIVE)", at: path)
        _ = try await loseAndPutBack(away, path, of: db, seenBy: look)
        let (there, met) = (atThePath(path), db.lossMet)
        #expect(try await refusal { try await insertIntoT(4, in: db) } == .byALoss(.beginWrite))
        #expect(atThePath(path) == there)
        #expect(db.lossMet == met, "a call that is refused by what is known looks for nothing")
        await db.closeGivingUpLostFiles()
      }
    }
  #endif

  /// The steps by which a person saves the rows need the copy and the two that read.
  @Test func aCopyAndTheCallsThatReadToRescueRowsGoOnOnceALossWasMetAndReadsAndWritesDoNot()
    async throws
  {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      #expect(db.lossMet == nil)
      try await Self.whileTheLogIsAway(from: path) { _ = try await db.lostFiles() }
      #expect(try await refusal { try await insertIntoT(3, in: db) } == .byALoss(.beginWrite))
      #expect(try await refusal { _ = try await rowCountOfT(in: db) } == .byALoss(.beginRead))
      #expect(try await rescuedRowCountOfT(in: db) == 2)
      let copy = folder.appending(path: "copy.db").path
      try await db.writeCopy(to: copy)
      #expect(try await rows(ofDatabaseAt: copy) == [1, 2])
      let asked = try await db.readToRescueRowsByTheWriter { _ in db.lossMet }
      #expect(asked != nil, "it can be asked in a body")
      await db.closeGivingUpLostFiles()
    }
  }

  private static func whileTheLogIsAway<T>(from path: String, _ body: () async throws -> T)
    async throws -> T
  {
    try FileManager.default.moveItem(atPath: path + "-wal", toPath: path + ".away")
    let given = try await body()
    try FileManager.default.moveItem(atPath: path + ".away", toPath: path + "-wal")
    return given
  }

  private static func lostLog(of path: String) -> [SQLiteLostFile] {
    [SQLiteLostFile(.log, path: path + "-wal", loss: .missing)]
  }

  /// Also where no look had found the loss before: this one notes it.
  @Test func nothingIsForgottenWhileAFileIsLost() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let lost = Self.lostLog(of: path)
      try await Self.whileTheLogIsAway(from: path) {
        for wasMet in [nil, lossMet(afterLooksThatNamed: lost)] {
          #expect(db.lossMet == wasMet)
          let forgetting = try await db.forgetLossMetOnAPersonsWord(
            lossMet(afterLooksThatNamed: lost))
          #expect(forgetting == .notForgotten(lostNow: lost))
        }
      }
      let there = atThePath(path)
      let met = lossMet(afterLooksThatNamed: lost, [])
      #expect(await db.close() == .stillOpen(lossMet: met))
      #expect(atThePath(path) == there)
      #expect(db.lossMet == met)
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func nothingIsForgottenWhereTheLookFails() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      try await Self.whileTheLogIsAway(from: path) { _ = try await db.lostFiles() }
      let shown = lossMet(afterLooksThatNamed: Self.lostLog(of: path))
      try #require(db.lossMet == shown)
      let met = SQLiteLossMet(
        looks: shown.looks + [SQLiteLookForLostFiles(lost: [], notAnswered: [.database])])
      let refusal = try errorOfACall(.lostFiles, extendedCode: 1802, onDatabaseAt: path)
      try await refusingTheLookForLostFiles(on: db) {
        await #expect(throws: refusal) { try await db.forgetLossMetOnAPersonsWord(shown) }
        #expect(db.lossMet == met)
        // the loss counts before the failure
        await #expect(
          throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
        ) {
          try await db.emptyWriteAheadLog()
        }
        #expect(await db.close() == .stillOpen(lossMet: met))
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aLossAfterThePersonsWordIsRememberedAgain() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let lost = Self.lostLog(of: path)
      for _ in 0..<2 {
        try await Self.whileTheLogIsAway(from: path) { _ = try await db.lostFiles() }
        #expect(db.lossMet == lossMet(afterLooksThatNamed: lost))
        #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
        #expect(db.lossMet == nil)
        #expect(try await db.lostFiles() == [])
        #expect(db.lossMet == nil, "a look that finds every file is nothing to remember then")
      }
      try await db.closeWithEveryFileThere()
      await #expect(throws: SQLiteError.closed) {
        try await db.forgetLossMetOnAPersonsWord(lossMet(afterLooksThatNamed: lost))
      }
    }
  }

  @Test func aLossThatAPersonWasNotShownIsNotForgottenByTheirWord() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let lost = Self.lostLog(of: path)
      try await Self.whileTheLogIsAway(from: path) { _ = try await db.lostFiles() }
      let shown = try #require(db.lossMet)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      _ = try await db.lostFiles()
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
      let there = atThePath(path)
      let met = lossMet(
        afterLooksThatNamed: lost, [SQLiteLostFile(.database, path: path, loss: .missing)],
        [])
      #expect(try await db.forgetLossMetOnAPersonsWord(shown) == .lossFoundMeanwhile(met))
      #expect(db.lossMet == met)
      #expect(await db.close() == .stillOpen(lossMet: met))
      #expect(atThePath(path) == there)
      #expect(try await db.forgetLossMetOnAPersonsWord(met) == .forgotten)
      try await db.closeWithEveryFileThere()
    }
  }

  /// A person is shown the loss while the file is away, and answers once it is back: that a look has found it back is no further loss.
  @Test func aLookThatFoundEveryFileAfterTheShowingHoldsNoForgettingUp() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let shown = try await Self.whileTheLogIsAway(from: path) {
        _ = try await db.lostFiles()
        return try #require(db.lossMet)
      }
      #expect(try await db.lostFiles() == [])
      try #require(
        db.lossMet
          == SQLiteLossMet(looks: shown.looks + [SQLiteLookForLostFiles(lost: [], notAnswered: [])])
      )
      #expect(try await db.forgetLossMetOnAPersonsWord(shown) == .forgotten)
      #expect(db.lossMet == nil)
      #expect(
        try await db.forgetLossMetOnAPersonsWord(shown) == .forgotten,
        "where no loss is remembered there is nothing to forget")
      try await db.closeWithEveryFileThere()
    }
  }

  enum Body: CaseIterable { case aRead, aWrite }

  /// The body looks while the close waits for it, and the file is back before the close itself looks.
  @Test(arguments: Body.allCases)
  func aCloseGoesByTheLookOfACallThatItWaitedFor(_ body: Body) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await database(folder)
        let closing = holds.latch()
        @Sendable func looks(_ look: () throws -> [SQLiteLostFile]) throws {
          try closing.hold()
          try FileManager.default.moveItem(atPath: path + "-wal", toPath: path + ".away")
          _ = try look()
          try FileManager.default.moveItem(atPath: path + ".away", toPath: path + "-wal")
        }
        let call = holds.task {
          switch body {
          case .aRead: try await db.read { tx in try looks(tx.lostFiles) }
          case .aWrite: try await db.write { tx in try looks(tx.lostFiles) }
          }
        }
        try await closing.waitEntered()
        let there = atThePath(path)
        let met = holds.task { await db.close() }
        try await untilCloseBegan(refusing: { _ = try await db.lostFiles() })
        closing.release()
        #expect(
          try await refusal { try await call.value }
            == .byALoss(body == .aRead ? .endRead : .commit))
        #expect(
          try await met.value
            == .stillOpen(lossMet: lossMet(afterLooksThatNamed: Self.lostLog(of: path), [])))
        #expect(atThePath(path) == there)
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// What a look learned of one file.
  private enum Learned: Hashable, CaseIterable {
    case there, missing, replaced, emptied, notAnswered

    var loss: SQLiteLostFile.Loss? {
      switch self {
      case .missing: .missing
      case .replaced: .replaced
      case .emptied: .emptied
      case .there, .notAnswered: nil
      }
    }
  }

  private static func look(_ learned: [Learned]) -> SQLiteLookForLostFiles {
    let files = zip(SQLiteLostFile.Kind.allCases, learned)
    return SQLiteLookForLostFiles(
      lost: files.compactMap { kind, learned in
        learned.loss.map { SQLiteLostFile(kind, path: "/data/\(kind)", loss: $0) }
      },
      notAnswered: files.filter { $0.1 == .notAnswered }.map(\.0))
  }

  /// README's steps for a person read a program's messages by the same table, under "One copy has everything".
  @Test func aCopyIsWholeOnlyWhereTheFileAloneTheFileAndItsLogOrAllThreeWereMissing() {
    let wholeAfter: Set<[Learned]> = [
      [.missing, .there, .there], [.missing, .missing, .there], [.missing, .missing, .missing],
    ]
    let whole = Self.look([.missing, .there, .there])
    #expect(!SQLiteLossMet(looks: wholeAfter.map(Self.look)).aCopyCanLackRows)
    for file in Learned.allCases {
      for log in Learned.allCases where log != .emptied {
        for index in Learned.allCases where index != .emptied {
          let learned = [file, log, index]
          // a look that names no lost file comes after one that does
          for looks in [[whole, Self.look(learned)], [whole, Self.look(learned), whole]] {
            #expect(
              SQLiteLossMet(looks: looks).aCopyCanLackRows == !wholeAfter.contains(learned),
              "\(looks)")
          }
        }
      }
    }
  }

  @Test func theWordsSayInWhichLookTheSystemDidNotAnswerOfWhichFile() {
    let met = SQLiteLossMet(looks: [
      Self.look([.missing, .notAnswered, .there]), Self.look([.notAnswered, .there, .notAnswered]),
    ])
    #expect(
      met.description.hasSuffix(
        "What was lost: nothing is at `/data/database` any more; the system did not say whether the log (`-wal`) is lost, then the system did not say whether the database's own file is lost; the system did not say whether the `-shm` file is lost"
      ), "\(met)")
    #expect(!met.description.contains("found none lost any more"), "no look answered so: \(met)")
  }

  @Test func aLookHasItsFilesInOneOrder() {
    let (file, log) = (
      SQLiteLostFile(.database, path: "/p", loss: .missing),
      SQLiteLostFile(.log, path: "/p-wal", loss: .missing)
    )
    #expect(
      SQLiteLookForLostFiles(lost: [log, file], notAnswered: [.sharedMemory])
        == SQLiteLookForLostFiles(lost: [file, log], notAnswered: [.sharedMemory]))
    #expect(
      SQLiteLookForLostFiles(lost: [], notAnswered: [.sharedMemory, .log]).notAnswered
        == [.log, .sharedMemory])
  }

  @Test func theWordsSayWhatWasLostThatItIsBackAndWhatIsNotToBeDone() {
    let lost = [SQLiteLostFile(.database, path: "/p", loss: .missing)]
    let steps =
      "https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database in their order. What was lost: nothing is at `/p` any more"
    #expect(
      lossMet(afterLooksThatNamed: lost).description
        == "a file of this open database was lost. This program may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of \(steps)"
    )
    #expect(
      lossMet(afterLooksThatNamed: lost, []).description
        == "a file of this open database was lost, and a later look found none lost any more: what is at the path can have what another program wrote meanwhile. This program may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so, write no copy with it, which could lack rows that its memory alone has, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of \(steps), then no file was lost any more"
    )
  }

  // iOS starts no other program.
  #if !os(iOS)
    @Test func oneWithoutALookIsRefused() async throws {
      let ended = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) { _ = SQLiteLossMet(looks: []) }
      let said = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(said.contains("SQLiteLossMet(looks:) was given no look, wanted one"), "\(said)")
    }

    @Test func oneWhoseFirstLookNamesNoLostFileIsRefused() async throws {
      let ended = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) {
        _ = SQLiteLossMet(looks: [SQLiteLookForLostFiles(lost: [], notAnswered: [.log])])
      }
      let said = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(
        said.contains(
          "SQLiteLossMet(looks:) was given a first look without a lost file, wanted one"),
        "\(said)")
    }

    @Test func aLookThatSaysTwoThingsOfOneFileIsRefused() async throws {
      let ended = try await #require(
        processExitsWith: .failure, observing: [\.standardErrorContent]
      ) {
        _ = SQLiteLookForLostFiles(
          lost: [SQLiteLostFile(.log, path: "/p-wal", loss: .missing)], notAnswered: [.log])
      }
      let said = try standardError(ended.standardErrorContent, endedBy: ended.exitStatus)
      #expect(said.contains("was given .log 2 times, wanted each file once"), "\(said)")
    }
  #endif
}
