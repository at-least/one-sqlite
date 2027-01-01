import Foundation
import OneSQLite
import TestSupport
import Testing

@Suite struct FileTests {
  @Test func aPathHoldingANULIsRefusedAndNoFileIsMade() async throws {
    try await withScratch { folder in
      let before = folder.appending(path: "short").path
      let path = before + "\0.db"
      let refused = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .madeIfMissing)
      }
      guard case .cannotOpen(path, nil, _) = refused else {
        Issue.record(
          "SQLiteDatabase(path: \(path.debugDescription), file: .madeIfMissing), a path holding a NUL, threw \(refused.map { "\($0)" } ?? "no SQLiteError"), want SQLiteError.cannotOpen with that path"
        )
        return
      }
      #expect(!FileManager.default.fileExists(atPath: before))
    }
  }

  /// It never had that log, so it says nothing of one, and makes none lost: the file is refused for what it holds.
  @Test func aWriterWhoseLogWasGoneBeforeItOpenedTheFileSaysNothingOfALostLog() async throws {
    try await withScratch { folder in
      let path = try await killedDatabase("app.db", holding: 1, in: folder)
      try FileManager.default.removeItem(atPath: path + "-wal")
      // no database behind its first bytes
      let file = try FileHandle(forWritingTo: URL(filePath: path))
      try file.seek(toOffset: 16)
      try file.write(contentsOf: Data(repeating: UInt8(ascii: "!"), count: 100))
      try file.close()
      let refused = #expect(throws: SQLiteError.self) {
        _ = try SQLiteDatabase(path: path, file: .mustExist)
      }
      guard case .cannotOpen(path, _, let failure) = refused else {
        Issue.record(
          "SQLiteDatabase(path: \(path), file: .mustExist) of a file that is no database behind its first bytes, its log gone, threw \(refused.map { "\($0)" } ?? "no SQLiteError"), want SQLiteError.cannotOpen with that path"
        )
        return
      }
      #expect(failure.filesChangedDuringTheOpen == nil, "it says: \(failure.message)")
      #expect(failure.isNotADatabase, "the code is \(failure.code)")
      #expect(failure.message == "file is not a database")
      #expect(failure.lostLog == nil)
    }
  }
}
