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
        try connection.holdsWhatItsLogHolds(Array(path.utf8CString))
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
      #expect(try !holds(path + ".none"))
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
        try connection.holdsWhatItsLogHolds(Array(path.utf8CString))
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
    return Connection.isOneLog({ next(&own) }, { next(&there) })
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
