import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// `Connection.lostFiles()` asks the system once for each path.
@Suite struct OneLookAtEachPathTests {
  @Test(arguments: SQLiteLostFile.Kind.allCases)
  func aFileThatIsPutBackAsItIsLookedForIsNotToldAsReplacedByItself(_ kind: SQLiteLostFile.Kind)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let end =
        switch kind {
        case .database: ""
        case .log: "-wal"
        case .sharedMemory: "-shm"
        }
      let path = try realPath(folder) + "/test.db" + end
      let away = path + ".away"
      try FileManager.default.moveItem(atPath: path, toPath: away)
      let lost = try await FileNumbers.doing(
        { #expect(unsafe rename(away, path) == 0) }, afterTheFirstLookAt: path
      ) {
        try await db.lostFiles()
      }
      #expect(lost == [SQLiteLostFile(kind, path: path, loss: .missing)])
      #expect(try await db.lostFiles() == [])
      await db.closeGivingUpLostFiles()
    }
  }
}
