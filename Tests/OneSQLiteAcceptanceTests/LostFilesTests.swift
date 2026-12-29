import Dispatch
import Foundation
import OneSQLite
import TestSupport
import Testing

/// What a program that runs has of a database whose files were lost at the path, and how it learns that they were.
@Suite struct LostFilesTests {
  /// SQLite opens the log by its path at a connection's first read. These four are the first of the four readers, side by
  /// side, so that each reader has one.
  @Test func eachReaderHasTheRowsOfADatabaseWhoseFilesWereDeletedBeforeItsFirstRead() async throws {
    try await withScratch { folder in
      let path = folder.appending(path: "test.db").path
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
      for end in ["", "-wal", "-shm"] { try FileManager.default.removeItem(atPath: path + end) }
      let counts = try await onEveryReader(of: db) { tx, _ in
        try tx.oneValue("SELECT count(*) FROM \"t\"") as Int64
      }
      #expect(counts == [1, 1, 1, 1])
      await db.closeGivingUpLostFiles()
    }
  }

  private func database(_ folder: URL) async throws -> (SQLiteDatabase, path: String) {
    let db = try await freshDatabase(folder)
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
    return (db, try realPath(folder) + "/test.db")
  }

  /// Asked of each reader too, as each has noted the three files for itself.
  @Test(arguments: FateOfTheFiles.allCases)
  func eachFileThatIsLostIsToldWithItsPathAndHow(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      #expect(try await db.lostFiles() == [])
      let lost = try fate.befall(path)
      #expect(try await db.lostFiles() == lost)
      let told = try await onEveryReader(of: db) { tx, _ in try tx.lostFiles() }
      #expect(told == Array(repeating: lost, count: db.readerCount))
      await db.closeGivingUpLostFiles()
    }
  }

  /// On the writer before the body has written and after it, and on a reader.
  @Test(arguments: FateOfTheFiles.allCases)
  func aBodyIsToldTheSameOnItsOwnConnection(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let whole = try await db.write { tx in
        let before = try tx.lostFiles()
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)")
        return try [before, tx.lostFiles()]
      }
      #expect(whole == [[], []])
      #expect(try await db.read { tx in try tx.lostFiles() } == [])
      let lost = try fate.befall(path)
      let told = try await db.readToRescueRowsByTheWriter { tx in
        let before = try tx.lostFiles()
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (3)")
        return try [before, tx.lostFiles()]
      }
      #expect(told == [lost, lost])
      #expect(try await db.readToRescueRows { tx in try tx.lostFiles() } == lost)
      await db.closeGivingUpLostFiles()
    }
  }

  /// A server that looks before it confirms a write, while slow reads have every reader.
  @Test func aWriteThatThrowsForALostFileWritesNothingAndWaitsForNoReader() async throws {
    struct FilesAreLost: Error { let files: [SQLiteLostFile] }
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await database(folder)
        let reads = try await holds.reads(db.readerCount, of: db)
        try FileManager.default.removeItem(atPath: path + "-wal")
        let ended = DispatchSemaphore(value: 0)
        let write = holds.task {
          defer { ended.signal() }
          try await db.write { tx in
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)")
            let lost = try tx.lostFiles()
            if !lost.isEmpty { throw FilesAreLost(files: lost) }
          }
        }
        try await waitOffPool(
          for: ended,
          awaiting: "the end of a write that asks tx.lostFiles() while four reads are held")
        let refused = await #expect(throws: FilesAreLost.self) { try await write.value }
        #expect(refused?.files == [SQLiteLostFile(.log, path: path + "-wal", loss: .missing)])
        try await reads.end()
        #expect(try await rowCountOfT(in: db) == 1)
        await db.closeGivingUpLostFiles()
      }
    }
  }

  @Test func nothingIsLostByWhatThePackageAndOtherConnectionsDo() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      let db = try SQLiteDatabase(path: path, file: .mustBeNew)
      #expect(try await db.lostFiles() == [], "of a file just made")
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
      }
      #expect(try await db.lostFiles() == [], "with the first write in the log alone")
      try await db.vacuum()
      #expect(try await db.lostFiles() == [], "after vacuum()")
      try await db.emptyWriteAheadLog()
      #expect(try await db.lostFiles() == [], "after emptyWriteAheadLog()")
      let other = try SQLiteDatabase(path: path, file: .mustExist)
      try await other.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
      try await other.closeWithEveryFileThere()
      #expect(try await db.lostFiles() == [], "after another connection wrote and closed")
      try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
      #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
      try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
      #expect(try await db.lostFiles() == [], "after the file was moved and put back")
      #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
      try await db.closeWithEveryFileThere()
    }
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// Its close is the last of its process, which removes the log where no other has the database open.
    @Test func theCloseOfAnotherProgramLosesNothing() async throws {
      try await withScratch { folder in
        let (db, path) = try await database(folder)
        let ended = try await onAThreadOfItsOwn {
          try Child(
            try productsFolder().appending(path: "sqlite3").path,
            arguments: [path, "INSERT INTO \"t\" (\"x\") VALUES (2)"], joiningErrors: true
          ).toItsEnd(within: patience, awaiting: "the end of sqlite3")
        }
        #expect(ended.status == 0, "sqlite3 printed \(ended.printed)")
        #expect(try await db.lostFiles() == [])
        #expect(try await rowCountOfT(in: db) == 2)
        try await db.closeWithEveryFileThere()
      }
    }
  #endif

  @Test func theFilesAreAskedForWhileAWriteIsUnderWay() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let (db, path) = try await database(folder)
        let write = try await holds.theWriter(of: db)
        try FileManager.default.removeItem(atPath: path)
        #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
        try await write.end()
        await db.closeGivingUpLostFiles()
      }
    }
  }

  @Test func aLostFileIsToldByThePathThatALinkLeadsTo() async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      try await db.closeWithEveryFileThere()
      let link = folder.appending(path: "link.db").path
      try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "test.db")
      let linked = try SQLiteDatabase(path: link, file: .mustExist)
      #expect(try await linked.lostFiles() == [])
      try FileManager.default.removeItem(atPath: path)
      #expect(
        try await linked.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
      await linked.closeGivingUpLostFiles()
    }
  }

  /// The path that the program gave is another text than the one it is told then, so its test compares the kind and the loss.
  @Test(arguments: SQLiteLostFile.Kind.allCases)
  func theKindOfALostFileIsAsWantedAlsoWhereAFolderOnTheWayIsALink(_ kind: SQLiteLostFile.Kind)
    async throws
  {
    try await withScratch { folder in
      let files = FileManager.default
      let home = folder.appending(path: "home")
      try files.createDirectory(at: home, withIntermediateDirectories: false)
      let link = folder.appending(path: "current")
      try files.createSymbolicLink(atPath: link.path, withDestinationPath: "home")
      let (db, path) = try await database(home)
      try await db.closeWithEveryFileThere()
      let given = link.path + "/test.db"
      let linked = try SQLiteDatabase(path: given, file: .mustExist)
      let end =
        switch kind {
        case .database: ""
        case .log: "-wal"
        case .sharedMemory: "-shm"
        }
      try files.removeItem(atPath: given + end)
      let lost = try await linked.lostFiles()
      #expect(lost.map(\.kind) == [kind])
      #expect(lost.map(\.loss) == [.missing])
      #expect(lost.map(\.path) == [path + end], "the link in `\(given)` is followed")
      await linked.closeGivingUpLostFiles()
    }
  }

  /// By the end of a path a program would take the database's own file here for a log.
  @Test func aDatabaseWhoseOwnNameEndsAsALogDoesIsToldAsTheDatabase() async throws {
    try await withScratch { folder in
      let path = folder.appending(path: "test-wal").path
      let db = try SQLiteDatabase(path: path, file: .mustBeNew)
      try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER) STRICT") }
      try FileManager.default.removeItem(atPath: path)
      #expect(try await db.lostFiles().map(\.kind) == [.database])
      await db.closeGivingUpLostFiles()
    }
  }

  /// SQLite takes a file of one byte for an empty one, and one of two bytes for none.
  @Test(arguments: [(0, true), (1, true), (2, false)])
  func aFileOfOneByteIsToldAsEmptied(_ bytes: Int, _ isToldSo: Bool) async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      try #require(unsafe truncate(path, off_t(bytes)) == 0)
      #expect(try await db.lostFiles().map(\.loss) == (isToldSo ? [.emptied] : []))
      await db.closeGivingUpLostFiles()
    }
  }

  /// As README has a person do where no other program opened the database by the link.
  @Test(arguments: [
    FateOfTheFiles.fileBehindALink, .logBehindALink, .sharedMemoryBehindALink,
  ])
  func aFileThatIsPutBackInThePlaceOfTheLinkToItIsNotLost(_ fate: FateOfTheFiles) async throws {
    try await withScratch { folder in
      let (db, path) = try await database(folder)
      let link = try #require(try fate.befall(path).first).path
      try #require(try await db.lostFiles() != [])
      try FileManager.default.removeItem(atPath: link)
      try FileManager.default.moveItem(atPath: link + ".elsewhere", toPath: link)
      #expect(try await db.lostFiles() == [])
      #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
      #expect(await db.close() == .closed)
      #expect(try await rows(ofDatabaseAt: path) == [1])
    }
  }

  /// How a path leads to an unharmed database through a link.
  enum Link: String, CaseIterable, CustomTestStringConvertible {
    case toTheFile = "the path is a link to the file"
    case toItsFolder = "the path leads through a link to the folder"
    case folderMovedSince =
      "the folder was moved while the database was open, and a link to it put in its place"
    var testDescription: String { rawValue }
  }

  @Test(arguments: Link.allCases)
  func aDatabaseThatALinkLeadsToIsUnharmed(_ link: Link) async throws {
    try await withScratch { folder in
      let files = FileManager.default
      let home = folder.appending(path: "home")
      try files.createDirectory(at: home, withIntermediateDirectories: false)
      let (first, path) = try await database(home)
      try await first.closeWithEveryFileThere()
      let given =
        switch link {
        case .toTheFile: folder.appending(path: "link.db").path
        case .toItsFolder: folder.appending(path: "current").path + "/test.db"
        case .folderMovedSince: path
        }
      switch link {
      case .toTheFile: try files.createSymbolicLink(atPath: given, withDestinationPath: path)
      case .toItsFolder:
        try files.createSymbolicLink(
          atPath: folder.appending(path: "current").path, withDestinationPath: "home")
      case .folderMovedSince: break
      }
      let db = try SQLiteDatabase(path: given, file: .mustExist)
      if link == .folderMovedSince {
        try files.moveItem(atPath: home.path, toPath: home.path + ".moved")
        try files.createSymbolicLink(atPath: home.path, withDestinationPath: "home.moved")
      }
      let lost = try await db.write { tx in
        try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)")
        return try tx.lostFiles()
      }
      #expect(lost == [])
      #expect(try await db.lostFiles() == [])
      try await db.emptyWriteAheadLog()
      #expect(try await db.lostFiles() == [])
      #expect(await db.close() == .closed)
      #expect(try await rows(ofDatabaseAt: given) == [1, 2])
    }
  }

  @Test(arguments: [
    (SQLiteLostFile.Loss.missing, "nothing is at `/p` any more"),
    (.replaced, "another file is at `/p`"),
    (.emptied, "the file at `/p` was emptied (it has one byte at the most)"),
  ])
  func aLostFileSaysWhatWasMetAndWhatComesOfIt(_ loss: SQLiteLostFile.Loss, _ met: String) {
    #expect(
      SQLiteLostFile(.database, path: "/p", loss: loss).description
        == "\(met), which this program has open as a part of its database. It may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database in their order. What it writes can be gone, with its end or before"
    )
  }

  // iOS starts no other program.
  #if !os(iOS)
    /// README's "Watch the files of an open database" says what a program and a person do then. Of a folder of no permission at all, and of one
    /// whose names may be listed and whose files may not be reached.
    @Test(arguments: [mode_t(0), 0o444])
    func theFilesInAFolderThatMayNotBeSearchedAreToldAsMissingAndAreThereUnharmed(_ shut: mode_t)
      async throws
    {
      try await withScratch { folder in
        guard
          permissionsBind(
            orSayNotHeld: "that files in a folder of mode \(shut) are told as missing")
        else { return }
        let home = folder.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let (db, path) = try await database(home)
        let search = String(
          try commandOfREADME("sudo -u <user> test -x '<folder>' && echo yes")
            .dropFirst("sudo -u <user> ".count)
        ).replacingOccurrences(of: "<folder>", with: "home")
        #expect(try await shell(search, in: folder) == "yes\n")
        try #require(unsafe chmod(home.path, shut) == 0)
        // withScratch cannot delete it shut
        defer { unsafe chmod(home.path, 0o700) }

        #expect(try await shell("\(search) || true", in: folder) == "")
        let lost = [
          SQLiteLostFile(.database, path: path, loss: .missing),
          SQLiteLostFile(.log, path: path + "-wal", loss: .missing),
          SQLiteLostFile(.sharedMemory, path: path + "-shm", loss: .missing),
        ]
        #expect(try await db.lostFiles() == lost)
        try await db.write { tx in
          #expect(try tx.lostFiles() == lost)
          try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)")
        }
        let met = lossMet(afterLooksThatNamed: lost)
        #expect(await db.close() == .stillOpen(lossMet: met))
        await #expect(
          throws: SQLiteError.filesAreLost(met, step: .emptyWriteAheadLog, log: path + "-wal")
        ) {
          try await db.emptyWriteAheadLog()
        }
        #expect(try await rowCountOfT(in: db) == 2, "reads and writes go on")
        try await db.writeCopy(to: folder.appending(path: "copy.db").path)

        try #require(unsafe chmod(home.path, 0o700) == 0)
        #expect(try await db.lostFiles() == [])
        let foundAgain = lossMet(afterLooksThatNamed: lost, [])
        #expect(await db.close() == .stillOpen(lossMet: foundAgain))
        #expect(try await db.forgetLossMetOnAPersonsWord(#require(db.lossMet)) == .forgotten)
        #expect(db.lossMet == nil)
        try await db.emptyWriteAheadLog()
        #expect(FileManager.default.contents(atPath: path + "-wal") == Data())
        try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (3)") }
        #expect(await db.close() == .closed)
        #expect(try await rows(ofDatabaseAt: path) == [1, 2, 3])
      }
    }
  #endif
}
