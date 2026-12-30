import Foundation
import OneSQLite
import OneSQLiteTesting
import TestSupport
import Testing

/// Each error that is made is the very one that a call or an open throws, by all its values and its words.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct ErrorsOfNoCallTests {
  @Test func aStatementOnADamagedFileThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      try await freshDatabase(folder).closeWithEveryFileThere()
      let file = try FileHandle(forUpdating: URL(filePath: path))
      let pages = try file.seekToEnd() / 4096
      try #require(pages == 2)
      try file.seek(toOffset: 4096)
      try file.write(contentsOf: Data(repeating: 0xff, count: 4096))
      try file.close()
      let db = try SQLiteDatabase(path: path, file: .mustExist)
      let thrown = await #expect(throws: SQLiteError.self) {
        try await db.read { tx in try tx.rows("SELECT \"x\" FROM \"t\"") }
      }
      let made = try errorOfACall(
        .statement("SELECT \"x\" FROM \"t\""), extendedCode: 11, onDatabaseAt: path)
      #expect(thrown == made)
      #expect(thrown?.description == made.description)
      #expect(made.openAgain == .notBeforeTheSteps)
      let emptied = await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
      #expect(
        try emptied == errorOfACall(.emptyWriteAheadLog, extendedCode: 11, onDatabaseAt: path))
      let closing = try errorOfACall(.close, extendedCode: 11, onDatabaseAt: path)
      #expect(await db.close() == .stillOpenAsAFileIsDamaged(closing))
      for call in [SQLiteFailingCall.close, .endRead] {
        #expect(throws: SQLiteTestingError.self) {
          try errorOfACall(call, extendedCode: 267, onDatabaseAt: path)
        }
      }
      await db.closeGivingUpLostFiles()
    }
  }

  /// Of a call that was not begun, and of one whose body ran, as another call had met the damage.
  @Test(arguments: [Int32(11), 522])
  func aCallThatIsRefusedByDamageWhichIsKnownThrowsTheErrorMadeForIt(_ code: Int32) async throws {
    for (call, begin, end) in [
      (OrdinaryCall.read, SQLiteFailingCall.beginRead, SQLiteFailingCall.endRead),
      (.write, .beginWrite, .commit),
    ] {
      try await withScratch { folder in
        let path = try realPath(folder) + "/test.db"
        let db = try await freshDatabase(folder)
        try await letSQLiteFindDamage(extendedCode: code, in: db)
        let (ending, beginning) = (
          await #expect(throws: SQLiteError.self) {
            try await call(db) { tx in _ = try? tx.rows("SELECT \"x\" FROM \"t\"") }
          },
          await #expect(throws: SQLiteError.self) { try await call(db) { _ in } }
        )
        for (thrown, step) in [(ending, end), (beginning, begin)] {
          let made = try errorOfACall(step, extendedCode: code, onDatabaseAt: path)
          #expect(thrown == made)
          #expect(thrown?.description == made.description)
        }
        await db.closeGivingUpLostFiles()
      }
    }
  }

  /// The refusals of `writeCopy(to:)` whose words are the package's own; that of a folder that cannot be synced is in CopyUnderWayTests.
  @Test func aCopyThatIsRefusedThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      let db = try await freshDatabase(folder)
      try await db.emptyWriteAheadLog()
      func made(_ code: Int32, at copy: String) throws -> SQLiteError {
        try errorOfACall(.writeCopy(to: copy), extendedCode: code, onDatabaseAt: path)
      }
      func thrown(at copy: String) async -> SQLiteError? {
        await #expect(throws: SQLiteError.self) { try await db.writeCopy(to: copy) }
      }
      let taken = folder.appending(path: "taken").path
      try Data().write(to: URL(filePath: taken))
      #expect(try await thrown(at: taken) == made(21, at: taken))
      let nowhere = folder.appending(path: "none/copy.db").path
      #expect(try await thrown(at: nowhere) == made(14, at: nowhere))
      let copy = folder.appending(path: "copy.db").path
      try #require(unsafe truncate(path, 4096) == 0)
      #expect(try await thrown(at: copy) == made(522, at: copy))
      for code: Int32 in [14, 21, 522, 11, 13] {
        guard case .cannotWriteCopy(copy, let failure) = try made(code, at: copy) else {
          Issue.record("the error made with \(code) is no cannotWriteCopy")
          continue
        }
        #expect(!failure.copyIsThereAlthoughTheCallThrew, "\(code)")
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aCallThatMeetsALockThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let wait = Duration.milliseconds(20)
        let db = try await freshDatabase(folder, busyTimeout: wait)
        let other = try await freshReaderAndWriter(of: folder)
        let path = try realPath(folder) + "/test.db"
        let held = try await holds.write(of: other)
        let write = await #expect(throws: SQLiteError.self) { try await db.write { _ in } }
        #expect(
          try write
            == errorOfACall(.beginWrite, extendedCode: 5, busyTimeout: wait, onDatabaseAt: path))
        let emptied = await #expect(throws: SQLiteError.self) { try await db.emptyWriteAheadLog() }
        #expect(
          try emptied
            == errorOfACall(
              .emptyWriteAheadLog, extendedCode: 5, busyTimeout: wait, onDatabaseAt: path))
        try await held.end()
        try await other.closeWithEveryFileThere()
        try await db.closeWithEveryFileThere()
      }
    }
  }

  private func freshReaderAndWriter(of folder: URL) async throws -> SQLiteDatabase {
    try SQLiteDatabase(path: folder.appending(path: "test.db").path, file: .mustExist)
  }

  @Test func aCommitThatAForeignKeyRefusesThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      let refused = await #expect(throws: SQLiteError.self) {
        try await db.write { tx in
          try tx.execute("CREATE TABLE \"p\" (\"id\" INTEGER PRIMARY KEY) STRICT")
          try tx.execute(
            "CREATE TABLE \"c\" (\"p\" INTEGER REFERENCES \"p\" DEFERRABLE INITIALLY DEFERRED) STRICT"
          )
          try tx.execute("INSERT INTO \"c\" VALUES (1)")
        }
      }
      let made = try errorOfACall(.commit, extendedCode: 787, onDatabaseAt: path)
      #expect(refused == made)
      guard case .constraint(let failure) = made else {
        Issue.record("errorOfACall gave \(made), want SQLiteError.constraint")
        return
      }
      #expect(failure.isForeignKeyRefusal)
      try await db.closeWithEveryFileThere()
    }
  }

  @Test func anOpenThatIsRefusedThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/none/app.db"
      let thrown = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .madeIfMissing)
      }
      #expect(try thrown == errorOfAnOpen(extendedCode: 14, ofDatabaseAt: path))
      let answers = try [522, 14, 5].map {
        try errorOfAnOpen(extendedCode: $0, ofDatabaseAt: path).openAgain
      }
      #expect(answers == [.notBeforeTheSteps, .notBeforeSomethingIsMended, .canGoThroughByItself])
    }
  }

  @Test func anOpenThatLosesItsLogThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      try await freshDatabase(folder).closeWithEveryFileThere()
      let path = try realPath(folder) + "/test.db"
      let thrown = await #expect(throws: SQLiteError.self) {
        try await losing(.log, duringTheOpenOf: path) {
          _ = try SQLiteDatabase(path: path, file: .mustExist)
        }
      }
      let made = try errorOfAnOpen(whoseFilesChanged: .logIsLost(.copied), ofDatabaseAt: path)
      #expect(thrown == made)
      #expect(thrown?.description == made.description)
    }
  }

  @Test func anOpenThatLosesItsSharedMemoryThrowsTheErrorMadeForIt() async throws {
    try await withScratch { folder in
      try await freshDatabase(folder).closeWithEveryFileThere()
      let path = try realPath(folder) + "/test.db"
      let thrown = await #expect(throws: SQLiteError.self) {
        try await losing(.sharedMemory, duringTheOpenOf: path) {
          _ = try SQLiteDatabase(path: path, file: .mustExist)
        }
      }
      let made = try errorOfAnOpen(whoseFilesChanged: .sharedMemoryIsGone, ofDatabaseAt: path)
      #expect(thrown == made)
      #expect(thrown?.description == made.description)
    }
  }

  @Test func anOpenWhoseFileIsGoneBesideALockHasTheCodeOfTheLock() throws {
    let made = try errorOfAnOpen(
      whoseFilesChanged: .fileIsGone, besides: 5, ofDatabaseAt: "/none/app.db")
    guard case .cannotOpen("/none/app.db", "/none/app.db-wal", let failure) = made else {
      Issue.record("errorOfAnOpen gave \(made), want SQLiteError.cannotOpen with the two paths")
      return
    }
    #expect(
      failure.filesChangedDuringTheOpen
        == SQLiteFilesOfARefusedOpen(
          lost: [SQLiteLostFile(.database, path: "/none/app.db", loss: .missing)]))
    #expect(failure.lostLog == nil)
    #expect(failure.code == 5)
    #expect(made.openAgain == .notBeforeTheSteps)
  }

  @Test(arguments: [0, 4, 9, 12, 21, 27, 100, 101, 1 << 8, 10 | 99 << 8, 26 | 1 << 8, -1])
  func aCodeThatNoCallThrowsIsRefused(_ code: Int32) {
    #expect(throws: SQLiteTestingError.self) {
      try errorOfACall(.statement("SELECT 1"), extendedCode: code, onDatabaseAt: "/app.db")
    }
    #expect(throws: SQLiteTestingError.self) {
      try errorOfAnOpen(extendedCode: code, ofDatabaseAt: "/app.db")
    }
  }

  @Test func anErrorThatNoCallThrowsIsRefusedWithWhatToGive() {
    let lock = #expect(throws: SQLiteTestingError.self) {
      try errorOfACall(.lostFiles, extendedCode: 5, onDatabaseAt: "/app.db")
    }
    #expect(
      lock?.description
        == "errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:) was asked for a call of `lostFiles` with the code 5, which none throws: give a code of https://sqlite.org/rescode.html whose last 8 bits are one of 10, as SQLiteFailure.extendedCode reads it"
    )
    #expect(throws: SQLiteTestingError.self) {
      try errorOfACall(.commit, extendedCode: 2067, onDatabaseAt: "/app.db")
    }
    #expect(throws: SQLiteTestingError.self) {
      try errorOfAnOpen(
        whoseFilesChanged: .logIsLost(.copied), besides: 26, ofDatabaseAt: "/app.db")
    }
    #expect(throws: SQLiteTestingError.self) {
      try errorOfAnOpen(
        whoseFilesChanged: .sharedMemoryIsGone, besides: 5, ofDatabaseAt: "/app.db")
    }
  }

  /// As an open and `writeCopy(to:)` refuse the same paths.
  @Test(arguments: [":memory:", "", "a\0b"])
  func aPathThatNamesNoFileIsRefusedInTheWordsOfAnOpen(_ path: String) async throws {
    let words =
      path == "a\0b"
      ? "the path holds a NUL character: give the path of a file on disk"
      : "the path names no file: give the path of a file on disk"
    let open = #expect(throws: SQLiteError.self) {
      try SQLiteDatabase(path: path, file: .mustExist)
    }
    #expect(open?.description.contains(words) == true, "\(open.debugDescription)")
    func refused(_ name: String, _ made: () throws -> SQLiteError) {
      let refusal = #expect(throws: SQLiteTestingError.self) { try made() }
      #expect(
        refusal?.description == "\(name) was given the path \(path.debugDescription): \(words)")
    }
    refused("errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:)") {
      try errorOfACall(.beginRead, extendedCode: 11, onDatabaseAt: path)
    }
    refused("errorOfAnOpen(extendedCode:message:busyTimeout:ofDatabaseAt:)") {
      try errorOfAnOpen(extendedCode: 11, ofDatabaseAt: path)
    }
    refused("errorOfAnOpen(whoseFilesChanged:besides:busyTimeout:ofDatabaseAt:)") {
      try errorOfAnOpen(whoseFilesChanged: .fileIsGone, ofDatabaseAt: path)
    }
    let losing = await #expect(throws: SQLiteTestingError.self) {
      try await losing(.log, duringTheOpenOf: path) {}
    }
    #expect(
      losing?.description
        == "losing(_:duringTheOpenOf:) was given the path \(path.debugDescription): \(words)")
  }

  @Test func theLookForLostFilesIsRefusedInTheBodyAloneOnEveryConnection() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      let refusal = try errorOfACall(.lostFiles, extendedCode: 1802, onDatabaseAt: path)
      try await refusingTheLookForLostFiles(on: db) {
        for _ in 0..<20 {
          await #expect(throws: refusal) { try await db.lostFiles() }
          await #expect(throws: refusal) { try await db.read { tx in try tx.lostFiles() } }
        }
        await #expect(throws: refusal) { try await db.write { tx in try tx.lostFiles() } }
        await #expect(throws: refusal) { try await db.emptyWriteAheadLog() }
        #expect(await db.close() == .stillOpenAsTheLookFailed(refusal))
        await #expect(throws: refusal, "a read gives no answer") { try await rowCountOfT(in: db) }
        await #expect(throws: refusal) { try await insertIntoT(1, in: db) }
        let count = try await rescuedRowCountOfT(in: db)
        #expect(count == 0)
        await #expect(throws: SQLiteTestingError.self) {
          try await refusingTheLookForLostFiles(on: db) {}
        }
      }
      for _ in 0..<20 { #expect(try await db.lostFiles() == []) }
      #expect(try await db.write { tx in try tx.lostFiles() } == [])
      let givenUp = try await refusingTheLookForLostFiles(on: db) {
        await db.closeGivingUpLostFiles()
      }
      #expect(givenUp == .theLookFailed(refusal))
      #expect(await db.close() == .closed)
    }
  }

  /// The program itself asks the system nothing more then, as the file is not at its path.
  @Test func theLookForLostFilesIsRefusedAlsoWhereTheFileIsGone() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      let refusal = try errorOfACall(.lostFiles, extendedCode: 1802, onDatabaseAt: path)
      try FileManager.default.removeItem(atPath: path)
      try await refusingTheLookForLostFiles(on: db) {
        await #expect(throws: refusal) { try await db.lostFiles() }
        await #expect(throws: refusal) { try await db.write { tx in try tx.lostFiles() } }
      }
      #expect(try await db.lostFiles() == [SQLiteLostFile(.database, path: path, loss: .missing)])
      await db.closeGivingUpLostFiles()
    }
  }
}
