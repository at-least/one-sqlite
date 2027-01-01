import Foundation
import OneSQLite
import TestSupport
import Testing

/// What stands beside the database's own file, where that one is there, sound, and may be written: SQLite needs the log (`-wal`)
/// and the `-shm` file for each write.
@Suite struct FilesBesideTests {
  /// A database in a folder of its own, `home`, with one row, 7.
  private struct Made {
    let home: URL
    let path: String

    func bytes(_ end: String) -> Data? { FileManager.default.contents(atPath: path + end) }
    func names() throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: home.path).sorted()
    }
  }

  /// `isRowInTheLog`: as a program leaves it that was killed. Otherwise the file is alone, as after `close()`.
  private func made(isRowInTheLog: Bool, in folder: URL) async throws -> Made {
    let home = folder.appending(path: "home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    let made = Made(home: home, path: try realPath(home) + "/app.db")
    let db = try await freshDatabase(folder)
    if isRowInTheLog { try await db.emptyWriteAheadLog() }
    try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
    if !isRowInTheLog { try await db.emptyWriteAheadLog() }
    for end in isRowInTheLog ? ["", "-wal"] : [""] {
      try FileManager.default.copyItem(
        atPath: folder.appending(path: "test.db").path + end, toPath: made.path + end)
    }
    try await db.closeWithEveryFileThere()
    return made
  }

  private func refusal(ofTheOpenOf path: String, as file: SQLiteFile = .mustExist) throws
    -> (error: SQLiteError, failure: SQLiteFailure)
  {
    let refused = try #require(throws: SQLiteError.self) {
      _ = try SQLiteDatabase(path: path, file: file)
    }
    guard case .cannotOpen(path, path + "-wal", let failure) = refused else { throw refused }
    return (refused, failure)
  }

  /// As a program leaves it that was killed. One of no bytes is another case: SQLite gives it the permissions of the database's file
  /// as it opens it, where it is of the same user, and the next open can write it.
  private static let sharedMemory = Data(count: 32768)

  private func mayOnlyRead(_ file: String) throws { try #require(unsafe chmod(file, 0o444) == 0) }

  /// A server started, said that it was up, and failed each request that wrote.
  @Test(arguments: ["-wal", "-shm"], [SQLiteFile.mustExist, .madeIfMissing])
  func aFileBesideTheDatabaseThatMayOnlyBeReadRefusesTheOpenAndNoRowIsTouched(
    _ end: String, _ file: SQLiteFile
  ) async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: true, in: folder)
      if end == "-shm" { try Self.sharedMemory.write(to: URL(filePath: made.path + end)) }
      let before = (file: made.bytes(""), log: made.bytes("-wal"))
      try mayOnlyRead(made.path + end)
      if !permissionsBind(
        orSayNotHeld: "the refusal for a \(end) that may only be read, opened as .\(file)")
      {
        #expect(try await rows(ofDatabaseAt: made.path) == [7])
        return
      }
      let (refused, failure) = try refusal(ofTheOpenOf: made.path, as: file)
      #expect(
        refused.description
          == "cannot open `\(made.path)`: this process may read the database and can write nothing to it. No row was changed, in the database's own file or in its log. Do not delete the -wal for this, as it can have rows that are in no other file: this process may read `\(made.path)\(end)` and not write it (Permission denied): it belongs to the user \(ownUser()) and has the permissions 0444, and this process runs as the user \(ownUser()): give this process the right to write it"
      )
      #expect(trouble(of: refused) == .notOpened)
      #expect(failure.filesChangedDuringTheOpen == nil)
      #expect(made.bytes("") == before.file)
      #expect(made.bytes("-wal") == before.log)
      try #require(unsafe chmod(made.path + end, 0o644) == 0)
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  @Test func whereBothFilesBesideTheDatabaseMayOnlyBeReadBothAreNamed() async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: true, in: folder)
      try Self.sharedMemory.write(to: URL(filePath: made.path + "-shm"))
      for end in ["-wal", "-shm"] { try mayOnlyRead(made.path + end) }
      if !permissionsBind(orSayNotHeld: "the refusal that names both files that may only be read") {
        return #expect(try await rows(ofDatabaseAt: made.path) == [7])
      }
      let words = try refusal(ofTheOpenOf: made.path).error.description
      for end in ["-wal", "-shm"] {
        #expect(words.contains("this process may read `\(made.path)\(end)` and not write it"))
      }
    }
  }

  /// SQLite gives a file of this user that has no byte the permissions of the database's file, and has opened it for reading alone by
  /// then: this open is refused, and the next one goes through. One that has bytes it leaves as it is. `openAgain` and the words say
  /// the same of each, and the path is opened again as they say.
  @Test(arguments: ["-wal", "-shm"], [false, true])
  func aFileBesideTheDatabaseThatMayOnlyBeReadIsToldAsWhatTheNextOpenMeets(
    _ end: String, _ hasBytes: Bool
  ) async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: end == "-shm" || hasBytes, in: folder)
      let file = made.path + end
      if end == "-shm" || !hasBytes {
        try (hasBytes ? Self.sharedMemory : Data()).write(to: URL(filePath: file))
      }
      try #require(unsafe chmod(file, 0o400) == 0)
      guard
        permissionsBind(
          orSayNotHeld: "the answer for a \(end) that may only be read, with bytes: \(hasBytes)")
      else { return }
      let refused = try refusal(ofTheOpenOf: made.path).error
      let words = refused.description
      let isTheFileNamed = words.contains(
        "this process may read `\(file)` and not write it (Permission denied): it belongs to the user \(ownUser()) and has the permissions 0400"
      )
      let isToldToOpenAgain = words.contains(
        "nothing is seen to hinder it by now, so open the database again")
      #expect(isTheFileNamed == hasBytes, "it says: \(words)")
      #expect(isToldToOpenAgain == !hasBytes, "it says: \(words)")
      #expect(
        refused.openAgain == (hasBytes ? .notBeforeSomethingIsMended : .canGoThroughByItself),
        "it says: \(words)")
      if hasBytes {
        #expect(
          try refusal(ofTheOpenOf: made.path).error == refused, "the next open meets the same")
        try #require(unsafe chmod(file, 0o600) == 0)
      }
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  /// SQLite gives a log and a `-shm` file that it makes the permissions of the database's file: made by an open that is refused, they
  /// would refuse the next one, once the file may be written.
  @Test func aDatabaseThatMayOnlyBeReadIsOpenedOnceItMayBeWrittenAndNothingIsMadeBesideIt()
    async throws
  {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: false, in: folder)
      try mayOnlyRead(made.path)
      if permissionsBind(orSayNotHeld: "the refusal for a database that may only be read") {
        let words = try refusal(ofTheOpenOf: made.path).error.description
        #expect(
          words
            == "cannot open `\(made.path)`: this process may read `\(made.path)` and not write it (Permission denied): it belongs to the user \(ownUser()) and has the permissions 0444, and this process runs as the user \(ownUser()): give this process the right to write it"
        )
        #expect(try made.names() == ["app.db"])
      }
      try #require(unsafe chmod(made.path, 0o644) == 0)
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  @Test(arguments: [SQLiteFile.mustExist, .madeIfMissing])
  func aDatabaseThatMayNotBeReadIsToldWithWhoseItIsAndItsPermissions(_ file: SQLiteFile)
    async throws
  {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: false, in: folder)
      try #require(unsafe chmod(made.path, 0) == 0)
      if permissionsBind(
        orSayNotHeld: "the refusal for a database that may not be read, opened as .\(file)")
      {
        let (refused, failure) = try refusal(ofTheOpenOf: made.path, as: file)
        #expect(
          refused.description
            == "SQLite cannot open `\(made.path)` (14): unable to open database file: this process may not read `\(made.path)` (Permission denied): it belongs to the user \(ownUser()) and has the permissions 00, and this process runs as the user \(ownUser()): give this process the right to read and write it"
        )
        #expect(failure.code == 14)
        #expect(try made.names() == ["app.db"])
      }
      try #require(unsafe chmod(made.path, 0o644) == 0)
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  enum NoFile: String, CaseIterable, CustomTestStringConvertible {
    case folder, pipe, socket, link
    var testDescription: String { rawValue }

    func befall(_ path: String) throws {
      switch self {
      case .folder:
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
      case .pipe: try #require(unsafe mkfifo(path, 0o600) == 0)
      case .socket: try Self.makeSocket(at: path)
      case .link:
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "nowhere")
      }
    }

    /// What the open says of `file`.
    func words(of file: String) -> String {
      self == .link
        ? "a link is at `\(file)`, and SQLite follows none there: the file itself has to be at that path"
        : "a \(self) is at `\(file)`, where SQLite has a file: move the \(self) to another place"
    }

    /// By a short link to its folder: the system takes some 100 bytes of a socket's path, and a scratch folder's can be longer.
    private static func makeSocket(at path: String) throws {
      let file = URL(filePath: path)
      let link = "/tmp/onesqlite-\(UUID().uuidString)"
      try FileManager.default.createSymbolicLink(
        atPath: link, withDestinationPath: file.deletingLastPathComponent().path)
      defer { _ = unsafe unlink(link) }
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      let name = Array((link + "/" + file.lastPathComponent).utf8CString)
      let room = MemoryLayout.size(ofValue: address.sun_path)
      try #require(name.count <= room)
      withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
        name.withUnsafeBytes { unsafe sunPath.copyMemory(from: $0) }
      }
      #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
      #else
        let stream = SOCK_STREAM
      #endif
      let made = Foundation.socket(AF_UNIX, stream, 0)
      try #require(made >= 0)
      defer { close(made) }
      let bound = withUnsafePointer(to: &address) {
        unsafe $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          unsafe bind(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      try #require(bound == 0, "bind gave the errno \(errno)")
    }
  }

  /// SQLite takes a folder at `-shm` for a file that may only be read, and a pipe at `-wal` for an empty log, which the last close
  /// deleted. Of a folder at `-journal` it says "disk I/O error" alone, and its open of a pipe there waits for another program. Of a
  /// link at `-shm` it says so once it has made a log, and one at `-journal` that leads nowhere it takes for nothing.
  @Test(
    .timeLimit(.minutes(testLimitInMinutes)), arguments: NoFile.allCases,
    ["-wal", "-shm", "-journal"])
  func whatIsNoFileBesideTheDatabaseIsNamedAndNothingIsWrittenOrMade(
    _ what: NoFile, _ end: String
  ) async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: end != "-wal", in: folder)
      try what.befall(made.path + end)
      let before = (names: try made.names(), file: made.bytes(""))
      for file in [SQLiteFile.mustExist, .madeIfMissing] {
        let (refused, failure) = try refusal(ofTheOpenOf: made.path, as: file)
        #expect(
          refused.description
            == "SQLite cannot open `\(made.path)` (14): unable to open database file: SQLite has the database's own file open, and could not open or make a file beside it. Put no other file at the path, and delete none beside it: the -wal can have rows that are in no other file, and the -journal what a database that is not in WAL needs to be whole again. What hinders it: \(what.words(of: made.path + end))"
        )
        #expect(failure.code == 14)
        #expect(trouble(of: refused) == .notOpened)
      }
      #expect(try made.names() == before.names)
      #expect(made.bytes("") == before.file)
      try FileManager.default.removeItem(atPath: made.path + end)
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  /// The open that makes the file asks what is beside the path before that: it made an empty file and was refused after that, and the
  /// next open as `.mustExist` said of the file that it can be what is left of a database.
  @Test(
    .timeLimit(.minutes(testLimitInMinutes)), arguments: NoFile.allCases,
    ["-wal", "-shm", "-journal"])
  func whatIsNoFileBesideAPathWhereNothingIsRefusesTheOpenAndNoFileIsMade(
    _ what: NoFile, _ end: String
  ) async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/app.db"
      try what.befall(path + end)
      for file in [SQLiteFile.mustBeNew, .madeIfMissing] {
        let (refused, failure) = try refusal(ofTheOpenOf: path, as: file)
        #expect(
          refused.description
            == "SQLite cannot open `\(path)` (14): unable to open database file: no file is at the path, and none was made, as SQLite could then not open or make a file beside it. Put no file at the path, and delete none beside it: the -wal can have rows that are in no other file, and the -journal what a database that is not in WAL needs to be whole again. What hinders it: \(what.words(of: path + end))"
        )
        #expect(failure.code == 14)
        #expect(
          try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["app.db" + end])
      }
      #expect(throws: SQLiteError.noFile(path: path, log: path + "-wal")) {
        _ = try SQLiteDatabase(path: path, file: .mustExist)
      }
      try FileManager.default.removeItem(atPath: path + end)
      try await SQLiteDatabase(path: path, file: .mustBeNew).closeWithEveryFileThere()
    }
  }

  /// SQLite deletes a log and a journal beside a file that it makes a database in, and opens the `-shm` file that is there. A link leads
  /// to the path here, beside whose target the files are.
  @Test(arguments: [false, true])
  func aSharedMemoryThatMayOnlyBeReadBesideAPathWhereNothingIsRefusesTheOpenAndNoFileIsMade(
    _ isALink: Bool
  ) async throws {
    guard
      permissionsBind(
        orSayNotHeld:
          "that a -shm that may only be read refuses the open where no database is, isALink \(isALink)"
      )
    else { return }
    try await withScratch { folder in
      let target = try realPath(folder) + "/app.db"
      let path = isALink ? try realPath(folder) + "/link.db" : target
      if isALink {
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "app.db")
      }
      try Self.sharedMemory.write(to: URL(filePath: target + "-shm"))
      try mayOnlyRead(target + "-shm")
      let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      let refused = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .madeIfMissing)
      }
      #expect(
        refused?.description.contains(
          "What hinders it: this process may read `\(target)-shm` and not write it") == true,
        "it says: \(String(describing: refused))")
      let newOne = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustBeNew)
      }
      if isALink {
        #expect(
          newOne == .fileExists(path: path), "a link is something, whatever is beside its target")
      } else {
        #expect(newOne == refused)
      }
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
    }
  }

  /// SQLite takes an empty file for none, so it does not delete it first, and opens it to write after the file has its first pages.
  @Test(arguments: ["-wal", "-journal"], [false, true])
  func anEmptyFileThatMayOnlyBeReadBesideNoDatabaseYetRefusesTheOpenAndNothingIsMade(
    _ end: String, isAnEmptyFileThere: Bool
  ) async throws {
    guard
      permissionsBind(
        orSayNotHeld:
          "that an empty \(end) that may only be read refuses the open, isAnEmptyFileThere \(isAnEmptyFileThere)"
      )
    else { return }
    try await withScratch { folder in
      let path = try realPath(folder) + "/app.db"
      if isAnEmptyFileThere { try Data().write(to: URL(filePath: path)) }
      try Data().write(to: URL(filePath: path + end))
      try mayOnlyRead(path + end)
      let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
      let refused = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .madeIfMissing)
      }
      #expect(
        refused?.description.contains(
          "What hinders it: this process may read `\(path)\(end)` and not write it") == true,
        "it says: \(String(describing: refused))")
      let newOne = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustBeNew)
      }
      #expect(newOne == (isAnEmptyFileThere ? .fileExists(path: path) : refused))
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
      if isAnEmptyFileThere {
        #expect(try Data(contentsOf: URL(filePath: path)).isEmpty, "the file was written to")
      }
    }
  }

  /// With both files there none has to be made. The superuser may write in the folder all the same.
  @Test func aFolderThatMayNotBeWrittenIsNoHindranceWhereAllThreeFilesAreThere() async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: true, in: folder)
      try Data().write(to: URL(filePath: made.path + "-shm"))
      try #require(unsafe chmod(made.home.path, 0o500) == 0)
      // withScratch cannot delete it shut
      defer { #expect(unsafe chmod(made.home.path, 0o700) == 0) }
      let db = try SQLiteDatabase(path: made.path, file: .mustExist)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (8)") }
      try await db.closeWithEveryFileThere()
      #expect(try await rows(ofDatabaseAt: made.path) == [7, 8])
    }
  }

  /// As a service finds it whose folder belongs to another user, after a `close()` that left the file alone. SQLite says "attempt to
  /// write a readonly database" of it, which the file is not.
  @Test func aFolderThatMayNotBeWrittenIsNamedWhereTheFileStandsAlone() async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: false, in: folder)
      try #require(unsafe chmod(made.home.path, 0o500) == 0)
      // withScratch cannot delete it shut
      defer { #expect(unsafe chmod(made.home.path, 0o700) == 0) }
      if !permissionsBind(orSayNotHeld: "the refusal that names a folder that may not be written") {
        return #expect(try await rows(ofDatabaseAt: made.path) == [7])
      }
      let words = try refusal(ofTheOpenOf: made.path).error.description
      #expect(
        words.hasSuffix(
          "What hinders it: no file is at `\(made.path)-wal` and at `\(made.path)-shm` and at `\(made.path)-journal`, and this process may not make one in that folder (Permission denied): give it the right to write in the folder"
        ), "it says: \(words)")
      #expect(try made.names() == ["app.db"])
    }
  }

  /// A database in WAL needs no journal, and one that holds nothing has never kept it from being opened.
  @Test func anEmptyJournalThatMayOnlyBeReadBesideADatabaseInWALHindersNothing() async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: false, in: folder)
      try Data().write(to: URL(filePath: made.path + "-journal"))
      try mayOnlyRead(made.path + "-journal")
      #expect(try await rows(ofDatabaseAt: made.path) == [7])
    }
  }

  /// The question whether the database can be written is asked by a transaction that writes nothing.
  @Test func anOpenThatIsTakenLeavesTheFileAndTheLogAsTheyWere() async throws {
    try await withScratch { folder in
      let made = try await made(isRowInTheLog: true, in: folder)
      let before = (file: made.bytes(""), log: made.bytes("-wal"))
      let db = try SQLiteDatabase(path: made.path, file: .mustExist)
      #expect(try await db.pagesWritten() == 0)
      #expect(made.bytes("") == before.file)
      #expect(made.bytes("-wal") == before.log)
      try await db.closeWithEveryFileThere()
    }
  }

  /// SQLite says whether it may write before it asks for the lock, so nothing has to be waited for. An open that waited would not
  /// come back before the write that holds the lock ends, which the test ends last.
  @Test(.timeLimit(.minutes(testLimitInMinutes)))
  func anOpenWhileAnotherConnectionWritesIsTakenAndDoesNotWaitForIt() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let first = try await freshDatabase(folder)
        let holding = try await holds.write(of: first)
        let path = folder.appending(path: "test.db").path
        let opened = DispatchSemaphore(value: 0)
        let opening = holds.task {
          try await onAThreadOfItsOwn {
            defer { opened.signal() }
            return try SQLiteDatabase(
              path: path, file: .mustExist, busyTimeout: longerThanPatience)
          }
        }
        let came = await Result {
          try await waitOffPool(for: opened, awaiting: "an open while another connection writes")
        }
        try await holding.end()
        let second = try await opening.value
        try came.get()
        try await second.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
        try await second.closeWithEveryFileThere()
        try await first.closeWithEveryFileThere()
      }
    }
  }
}
