import CSQLite
import Foundation
import TestSupport
import Testing

/// The patches of SQLite's own check-ins for a connection that leaves WAL mode. No statement of the package does, as each runs
/// within a transaction, where SQLite refuses the change, so the connections here are SQLite's own, over the library as this
/// package builds it. Each test names its check-in.
@Suite struct LeavingWalTests {
  /// de7c74860b, walmode.test, by the statements of the report that it mends, https://sqlite.org/bugs/forumpost/
  /// 2026-12-27T11:15:30Z: a connection that has pages of a WAL database in its cache, and has not read since another connection
  /// committed a change that wrote no page 1, kept those pages when it left WAL mode, as the change counter is the same; its
  /// next write put them over that commit. The committed row was gone, and the index that named it was wrong.
  @Test func aRowCommittedByAnotherConnectionStaysWhereAConnectionWithOlderPagesLeavesWalMode()
    async throws
  {
    try await withScratch { folder in
      let path = folder.appending(path: "wal.db").path
      let writer = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        running: """
          PRAGMA journal_mode=WAL;
          CREATE TABLE t(v, p);
          CREATE INDEX i ON t(p, v);
          INSERT INTO t VALUES (1, 'a');
          """)
      unsafe sqlite3_close_v2(writer)
      // a connection that has written nothing of the file: the pages it reads stay in its cache
      let first = try unsafe otherConnection(path, flags: SQLITE_OPEN_READWRITE, running: "")
      defer { unsafe sqlite3_close_v2(first) }
      let before = try unsafe texts(first, "SELECT v FROM t NOT INDEXED")
      #expect(before == ["1"])
      let second = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE, running: "INSERT INTO t VALUES (2, 'b')")
      unsafe sqlite3_close_v2(second)
      // leaves WAL mode without having read the other's commit
      #expect(try unsafe texts(first, "PRAGMA journal_mode=DELETE") == ["delete"])
      _ = try unsafe texts(first, "INSERT INTO t VALUES (3, 'c')")
      let rows = try unsafe texts(first, "SELECT group_concat(v) FROM t NOT INDEXED")
      #expect(rows == ["1,2,3"])
      let check = try unsafe texts(first, "PRAGMA integrity_check")
      #expect(check == ["ok"])
    }
  }

  /// e57331fd7f, walpersist.test 5: with SQLITE_FCNTL_PERSIST_WAL the log's file was kept where a connection left WAL mode, and
  /// its next statement read by that log again, in WAL mode unseen. A VACUUM with another page size then wrote pages of the new
  /// size beside a log of the old one: no connection could read the database from there on.
  @Test(arguments: ["delete", "truncate", "persist", "memory"])
  func aDatabaseWhoseLogIsKeptIsReadAfterItLeavesWalModeAndTakesAnotherPageSize(mode: String)
    async throws
  {
    try await withScratch { folder in
      let path = folder.appending(path: "persistent.db").path
      let db = try unsafe otherConnection(
        path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, running: "")
      defer { unsafe sqlite3_close_v2(db) }
      var on: Int32 = 1
      let kept = unsafe sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &on)
      try #require(kept == SQLITE_OK)
      for sql in [
        "PRAGMA page_size=1024", "PRAGMA journal_mode=WAL",
        "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)",
        "INSERT INTO t VALUES (1, 'one'), (2, 'two')",
      ] { _ = try unsafe texts(db, sql) }
      #expect(FileManager.default.fileExists(atPath: path + "-wal"))
      #expect(try unsafe texts(db, "PRAGMA journal_mode=\(mode)") == [mode])
      #expect(!FileManager.default.fileExists(atPath: path + "-wal"))
      for sql in ["PRAGMA page_size=4096", "VACUUM"] { _ = try unsafe texts(db, sql) }
      #expect(try unsafe texts(db, "SELECT count(*) FROM t") == ["2"])
      #expect(try unsafe texts(db, "PRAGMA page_size") == ["4096"])
      let check = try unsafe texts(db, "PRAGMA integrity_check")
      #expect(check == ["ok"])
      let anew = try unsafe otherConnection(path, flags: SQLITE_OPEN_READWRITE, running: "")
      defer { unsafe sqlite3_close_v2(anew) }
      #expect(try unsafe texts(anew, "SELECT count(*) FROM t") == ["2"])
      let checkAnew = try unsafe texts(anew, "PRAGMA integrity_check")
      #expect(checkAnew == ["ok"])
    }
  }

  /// The text of the first column of each row of `sql`, or the refusal of SQLite's.
  private func texts(_ db: OpaquePointer, _ sql: String) throws -> [String] {
    var statement: OpaquePointer?
    let prepared = unsafe sqlite3_prepare_v2(db, sql, -1, &statement, nil)
    guard prepared == SQLITE_OK else {
      throw TestSupportFailure(
        "sqlite3_prepare_v2 of \(sql.debugDescription) gave \(prepared), \(unsafe String(cString: sqlite3_errmsg(db))), wanted SQLITE_OK (0)"
      )
    }
    defer { unsafe sqlite3_finalize(statement) }
    var found: [String] = []
    while true {
      let stepped = unsafe sqlite3_step(statement)
      if stepped == SQLITE_DONE { return found }
      guard stepped == SQLITE_ROW else {
        throw TestSupportFailure(
          "sqlite3_step of \(sql.debugDescription) gave \(stepped), \(unsafe String(cString: sqlite3_errmsg(db))), wanted SQLITE_ROW (100) or SQLITE_DONE (101)"
        )
      }
      found.append(
        unsafe statement.map { unsafe String(cString: sqlite3_column_text($0, 0)) } ?? "")
    }
  }
}
