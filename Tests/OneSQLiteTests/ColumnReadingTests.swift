import CSQLite
import Foundation
import TestSupport
import Testing

@testable import OneSQLite

@Suite struct ColumnReadingTests {
  @Test func aTextSQLiteHasNoMemoryForIsNoEmptyText() {
    unsafe #expect(ColumnReading.text(nil, count: 0) == .outOfMemory)
  }

  // Apple's systems hold no process to RLIMIT_AS
  #if os(Linux)
    /// SQLite writes the zeros of a `zeroblob` out as the column is read, and has a NULL of no bytes there once it had no memory for them.
    /// In a process of its own, whose address space has no room for these.
    @Test func aBlobSQLiteHasNoMemoryForIsNoEmptyBlob() async throws {
      try await withScratch { folder in
        _ = await #expect(processExitsWith: .success) { [folder = folder as URL] in
          let db = try await freshDatabase(folder)
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
          try #require(limitTheAddressSpace(toWhatItHasAnd: 200))
          let refused = await #expect(throws: SQLiteError.self) {
            try await db.read { tx in
              try tx.forEachRow("SELECT zeroblob(900000000 * \"x\") AS \"zeros\" FROM \"t\"") {
                row in
                let zeros: Data = try row["zeros"]
                Issue.record("a blob of 900000000 bytes was given as one of \(zeros.count)")
              }
            }
          }
          guard case .failed(let failure) = refused else {
            Issue.record("the read threw \(String(describing: refused)), want SQLiteError.failed")
            return
          }
          #expect(failure.code == SQLITE_NOMEM)
        }
      }
    }
  #endif
}
