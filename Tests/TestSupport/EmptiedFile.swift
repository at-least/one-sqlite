public import Foundation
public import OneSQLite
import Testing

/// A database whose file is emptied once SQLite has copied the whole log into it, as it does by itself after a commit once the log has 1000
/// pages. The pages that were copied are in the log alone then.
public enum LongLogThatWasCopied {
  /// One row, and as many pages in the log as SQLite waits for before it copies them, by the last write: each page of the log is in the file.
  /// They are of few pages of the database, so that the connection which writes keeps all of these in its memory, and fails at none.
  public static func database(_ folder: URL) async throws -> (
    SQLiteDatabase, path: String
  ) {
    let db = try SQLiteDatabase(
      path: folder.appending(path: "test.db").path, file: .mustBeNew,
      busyTimeout: longerThanPatience)
    try await db.write { tx in
      try tx.execute("CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT) STRICT")
      try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('from before')")
      try tx.execute("CREATE TABLE \"big\" (\"body\" BLOB) STRICT")
      try tx.execute("INSERT INTO \"big\" (\"body\") VALUES (randomblob(400000))")
    }
    let path = try realPath(folder) + "/test.db"
    // each page has 24 bytes before it in the log
    while try Data(contentsOf: URL(filePath: path + "-wal")).count < 32 + 1000 * (24 + 4096) {
      try await db.write { tx in
        try tx.execute("UPDATE \"big\" SET \"body\" = randomblob(400000)")
      }
    }
    try #require(try await words(inTheFileAlone: path) == ["from before"])
    return (db, path)
  }

  /// Those of the database's file with no log beside it: what is there once every program that has it open was killed.
  public static func words(inTheFileAlone path: String) async throws -> [String] {
    let alone = path + ".alone"
    try FileManager.default.copyItem(atPath: path, toPath: alone)
    let db = try SQLiteDatabase(path: alone, file: .mustExist)
    let words: [String] = try await db.read(words)
    try await db.closeWithEveryFileThere()
    try FileManager.default.removeItem(atPath: alone)
    return words
  }

  public static func words(_ tx: SQLiteReadTx) throws -> [String] {
    try tx.values("SELECT \"body\" FROM \"n\" ORDER BY \"id\"")
  }
}
