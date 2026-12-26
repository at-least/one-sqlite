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
      func holds(_ path: String) -> Bool {
        connection.holdsWhatItsLogHolds(Array(path.utf8CString))
      }
      try write("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
      let (log, copy) = (path + "-wal", path + ".copy")
      try FileManager.default.copyItem(atPath: log, toPath: copy)
      #expect(holds(log))
      #expect(holds(copy))
      try write("INSERT INTO \"t\" VALUES (1)")
      #expect(holds(log))
      #expect(!holds(copy), "it lacks what was written since")
      var bytes = try Data(contentsOf: URL(filePath: log))
      bytes[16] ^= 1
      try bytes.write(to: URL(filePath: copy))
      #expect(!holds(copy), "it is as long, and has another salt")
      #expect(!holds(path + ".none"))
    }
  }
}
