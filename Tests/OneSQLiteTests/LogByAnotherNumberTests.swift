import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// On macOS a FAT or exFAT volume gives a log another number with its first byte. No test has such a volume: what is held here is how a
/// log is told by what it holds, which `lostFiles()` asks there alone.
@Suite struct LogByAnotherNumberTests {
  @Test func aLogIsToldByItsFirstBytesAndItsLength() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      let connection = try Connection(writing: path, file: .mustBeNew, busyTimeout: .seconds(1))
      defer { connection.close() }
      func write(_ sql: SQL) throws {
        _ = try connection.execute(sql.text, binding: sql.binds, pieces: sql.pieces)
      }
      func holds(_ path: String) throws -> Bool {
        try connection.lossByWhatItsLogHolds(at: Array(path.utf8CString)) == nil
      }
      try write("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
      let (log, copy) = (path + "-wal", path + ".copy")
      try FileManager.default.copyItem(atPath: log, toPath: copy)
      #expect(try holds(log))
      #expect(try holds(copy))
      try write("INSERT INTO \"t\" VALUES (1)")
      #expect(try holds(log))
      #expect(try !holds(copy), "it lacks what was written since")
      var bytes = try Data(contentsOf: URL(filePath: log))
      bytes[16] ^= 1
      try bytes.write(to: URL(filePath: copy))
      #expect(try !holds(copy), "it is as long, and has another salt")
    }
  }

  /// As the open leaves it that finds a log with pages, once `emptyWriteAheadLog()` has emptied that: nothing is lost then, and a
  /// close that took it for a loss would leave a sound database open.
  @Test func aLogThatWasEmptiedIsTheOneOfNoBytesAtThePathUntilEitherIsWrittenTo() async throws {
    try await withScratch { folder in
      let path = try realPath(folder) + "/test.db"
      let connection = try Connection(writing: path, file: .mustBeNew, busyTimeout: .seconds(1))
      defer { connection.close() }
      func holds(_ path: String) throws -> Bool {
        try connection.lossByWhatItsLogHolds(at: Array(path.utf8CString)) == nil
      }
      func write(_ sql: SQL) throws {
        _ = try connection.execute(sql.text, binding: sql.binds, pieces: sql.pieces)
      }
      try write("CREATE TABLE \"t\" (\"x\" INTEGER)")
      let (log, other) = (path + "-wal", path + ".other")
      try Data().write(to: URL(filePath: other))
      #expect(try !holds(other), "the one that is open has pages to lose")
      _ = try connection.pragma("PRAGMA wal_checkpoint(TRUNCATE)", during: .open)
      try #require(FileManager.default.contents(atPath: log) == Data())
      #expect(try holds(log))
      #expect(try holds(other), "another program's, before its first write")
      try Data(count: 1).write(to: URL(filePath: other))
      #expect(try !holds(other))
      try Data().write(to: URL(filePath: other))
      try write("INSERT INTO \"t\" VALUES (1)")
      #expect(try !holds(other))
      #expect(try holds(log))
    }
  }

  /// A log and what `lossByWhatItsLogHolds(at:)` tells of a path beside it.
  private static func withALog(
    _ body: (_ folder: String, _ loss: (String) throws -> SQLiteLostFile.Loss?) async throws
      -> Void
  ) async throws {
    try await withScratch { folder in
      let folder = try realPath(folder)
      let connection = try Connection(
        writing: folder + "/test.db", file: .mustBeNew, busyTimeout: .seconds(1))
      defer { connection.close() }
      let table: SQL = "CREATE TABLE \"t\" (\"x\" INTEGER) STRICT"
      _ = try connection.execute(table.text, binding: table.binds, pieces: table.pieces)
      let log = folder + "/test.db-wal"
      try #require(try connection.lossByWhatItsLogHolds(at: Array(log.utf8CString)) == nil)
      try await body(folder) { try connection.lossByWhatItsLogHolds(at: Array($0.utf8CString)) }
    }
  }

  /// The look at its number found a file there: the later answer counts.
  @Test func aLogThatWentBeforeItWasReadIsMissingAndNotReplaced() async throws {
    try await Self.withALog { folder, loss in
      let another = folder + "/another"
      try Data("another program's".utf8).write(to: URL(filePath: another))
      #expect(try loss(another) == .replaced)
      #expect(try loss(folder + "/none") == .missing)
      #expect(try loss(another + "/below-a-file") == .missing)
      let circle = folder + "/circle"
      try FileManager.default.createSymbolicLink(atPath: circle, withDestinationPath: circle)
      #expect(try loss(circle) == .missing)
      guard permissionsBind(orSayNotHeld: "a log in a folder that was shut is told as missing")
      else { return }
      let shut = folder + "/shut"
      try FileManager.default.createDirectory(
        atPath: shut, withIntermediateDirectories: false)
      try FileManager.default.copyItem(atPath: folder + "/test.db-wal", toPath: shut + "/log")
      #expect(unsafe chmod(shut, 0) == 0)
      defer { #expect(unsafe chmod(shut, 0o700) == 0) }
      #expect(try loss(shut + "/log") == .missing)
    }
  }

  /// It may be the log, so no loss is told: neither of a file that this process may not open, nor of one that it cannot read or measure.
  @Test func aLogThatCannotBeReadIsNotToldAsLost() async throws {
    try await Self.withALog { folder, loss in
      func expectNoAnswer(at path: String, by reason: Int32) {
        let refusal = #expect(throws: FileIdentity.NotAnswered.self) { try loss(path) }
        let words = refusal?.words ?? ""
        #expect(words.contains("`\(path)`"), "\(words)")
        #expect(words.contains("(errno \(reason))"), "\(words)")
      }
      let (own, copy) = (folder + "/test.db-wal", folder + "/copy")
      try FileManager.default.copyItem(atPath: own, toPath: copy)
      #expect(try loss(copy) == nil)
      try await FileNumbers.notAnswering(theNextFstatOfTheFileAt: copy, by: EIO) {
        expectNoAnswer(at: copy, by: EIO)
      }
      // by SQLite's question of the log that is open
      try await FileNumbers.notAnswering(theNextFstatOfTheFileAt: own, by: EIO) {
        expectNoAnswer(at: own, by: EIO)
      }
      let noFile = folder + "/folder"
      try FileManager.default.createDirectory(
        atPath: noFile, withIntermediateDirectories: false)
      expectNoAnswer(at: noFile, by: EISDIR)
      guard permissionsBind(orSayNotHeld: "a log that may not be opened is not told as lost")
      else { return }
      #expect(unsafe chmod(copy, 0) == 0)
      expectNoAnswer(at: copy, by: EACCES)
    }
  }

  @Test func aSignalThatInterruptedAQuestionOfALogHasItAskedAgain() async throws {
    try await Self.withALog { folder, loss in
      let (own, copy) = (folder + "/test.db-wal", folder + "/copy")
      try FileManager.default.copyItem(atPath: own, toPath: copy)
      for asked in [own, copy] {
        try await FileNumbers.notAnswering(theNextFstatOfTheFileAt: asked, by: EINTR) {
          let found = try loss(copy)
          #expect(found == nil)
        }
      }
    }
  }

  /// Every question of a look goes by it: `open`, `pread` and `statfs` too, of which no test can have the system answer so.
  @Test func aQuestionIsAskedAgainAfterASignalAndAfterNoOtherReason() throws {
    var reasons = [EINTR, EINTR, 0]
    var times = 0
    func question() -> Int? {
      times += 1
      errno = reasons.removeFirst()
      return errno == 0 ? 7 : nil
    }
    #expect(try FileIdentity.asked(question) == 7)
    #expect(times == 3)
    (reasons, times) = ([EINTR, EIO, 0], 0)
    let refusal = #expect(throws: FileIdentity.Reason.self) { try FileIdentity.asked(question) }
    #expect(refusal?.number == EIO)
    #expect(times == 2)
  }

  private static func log(_ size: Int64, _ salt: UInt8) -> Connection.LogNow {
    Connection.LogNow(
      size: size, firstBytes: size == 0 ? [] : [UInt8](repeating: salt, count: 32))
  }

  /// What the looks find in their turn, the last again and again: the open log, the one at the path, the open log, …
  private static func isOneLog(own: [Connection.LogNow], there: [Connection.LogNow]) -> Bool {
    var (own, there) = (own[...], there[...])
    func next(_ looks: inout ArraySlice<Connection.LogNow>) -> Connection.LogNow? {
      looks.count > 1 ? looks.popFirst() : looks.first
    }
    return Connection.loss(of: { next(&own) }, by: { next(&there) }) == nil
  }

  /// Another connection comes between the look at the open log and the one at the path.
  @Test func aLogThatChangesBetweenTwoLooksIsNotTakenForAnother() {
    let (long, longer, empty) = (Self.log(4152, 1), Self.log(8272, 1), Self.log(0, 1))
    let anew = Self.log(4152, 2)
    #expect(Self.isOneLog(own: [long], there: [long]))
    #expect(Self.isOneLog(own: [long, longer], there: [longer]), "it was added to")
    #expect(Self.isOneLog(own: [long, empty], there: [empty]), "it was emptied")
    #expect(Self.isOneLog(own: [long, anew], there: [anew]), "it was begun anew")
    #expect(Self.isOneLog(own: [empty, long], there: [long]), "it had its first write")
    #expect(Self.isOneLog(own: [long, empty, anew], there: [empty, anew]))
  }

  @Test func anotherLogIsToldFromTheOpenOneAlsoWhereThatChangesMeanwhile() {
    let (long, longer, empty) = (Self.log(4152, 1), Self.log(8272, 1), Self.log(0, 1))
    let another = Self.log(4152, 2)
    #expect(!Self.isOneLog(own: [long], there: [another]))
    #expect(!Self.isOneLog(own: [long], there: [empty]))
    #expect(!Self.isOneLog(own: [empty], there: [long]))
    #expect(!Self.isOneLog(own: [longer], there: [long]), "a copy that lacks the last pages")
    #expect(!Self.isOneLog(own: [long, longer], there: [another]))
    #expect(!Self.isOneLog(own: [long, empty], there: [long]))
  }
}
