public import OneSQLite

/// For a test of what a program does once a call of its own has met a damaged file: from here on SQLite finds the damage by itself, in the next
/// statement on `db` that reads a page of a table or an index, whichever table that is, and whatever a connection had in memory before.
///
///     try await letSQLiteFindDamage(extendedCode: 11, in: db)
///     await #expect(throws: SQLiteError.self) { try await program.showTheList() }
///     #expect(db.damageMet != nil)
///
/// All that follows is what happens to a program, and not made up: the error of the statement, `db.damageMet` in the body and after it, what becomes
/// of a body that catches the error and returns, the answer of `db.close()`, the errors of `db.emptyWriteAheadLog()` and `db.vacuum()`, and that
/// SQLite copies no log into the file any more, and begins none anew. Only the bytes that SQLite reads are made up, as it gets them from the system.
///
/// `extendedCode` is one of two, as `SQLiteFailure.extendedCode` reads it:
/// - 11: a page of the database is malformed, in its file or in the log.
/// - 522: the log ends before a page, as one does that something cut. SQLite says so of the log alone, so this first has it write every page of the
///   database into the log, by a `VACUUM`: a table without an `INTEGER PRIMARY KEY` can have other rowids after it.
///
/// **From the call on that met it every `read` and every `write` throws**, that call itself also where its body caught the error, and nothing
/// that a write did is kept. `db.readToRescueRows` and `db.readToRescueRowsByTheWriter` run their body still, and a statement in it that reads a
/// page meets the damage again. Until a call has met it they go through as ever, as one does whose statements read no page.
///
/// **The damage stays until the database is closed**, and there is no call that ends it, as `db.damageMet` stays: no program has a database that
/// met damage and is sound again. `db.closeGivingUpLostFiles()` closes it, as `db.close()` leaves one open that has met damage.
///
/// The files are never damaged: what the connections of `db` read is changed on its way to them, and what they write is not. So a test opens the path
/// anew afterwards, and finds each row that was committed. Another `SQLiteDatabase` at the same path meets nothing.
///
/// A statement meets nothing that reads no page but the first of the database's file, as `PRAGMA user_version`, or a read of `sqlite_schema` where
/// that is short, or one that finds a page in memory which the same `write` has written. With 522 one meets nothing either once another connection
/// has copied the log into the file: open the database once in such a test. With 522 a copy of the log meets the damage too, as it reads the log:
/// `db.emptyWriteAheadLog()`, and the one that SQLite makes by itself after a commit once the log has 1,000 pages, which throws nothing and leaves
/// `db.damageMet`.
///
/// It has each connection of `db` by itself, and returns once each has it, so it waits for the calls of `db` under way: a test that holds a read or a
/// write open meanwhile waits here for good. For damage that a call meets which is under way already, call this first and let the call read later, as
/// after a latch in its body. A caller that is cancelled is told once it is through.
///
/// Throws `SQLiteTestingError`, and does nothing, for another code, for a second call for the same database, for one that has met damage before, and
/// for 11 where the database has `auto_vacuum`; and `SQLiteError.closed` for a closed one. For the error alone, without a database that has met
/// it, there is `errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:)`.
public func letSQLiteFindDamage(extendedCode: Int32, in db: SQLiteDatabase) async throws {
  let name = "letSQLiteFindDamage(extendedCode:in:)"
  guard extendedCode == 11 || extendedCode == 522 else {
    throw SQLiteTestingError(
      description:
        "\(name) was asked for the code \(extendedCode), and has SQLite find 11, a malformed page, or 522, a page that is gone from the log: \(howToGet(extendedCode))"
    )
  }
  switch try await db.beginMeetingDamage(extendedCode: extendedCode) {
  case .begun: return
  case .hadBegun:
    throw SQLiteTestingError(
      description:
        "\(name) was called for a database for which it was called before, whose damage stays until it is closed: call it once for each database, and give each test a database of its own"
    )
  case .hadMet(let code):
    throw SQLiteTestingError(
      description:
        "\(name) was called for a database of which a call has met a damaged file before, by the code \(code), which db.damageMet keeps: call it before anything damages the files, on a database of the test's own"
    )
  case .hasPagesOfPlaces:
    throw SQLiteTestingError(
      description:
        "\(name) was asked for the code 11 in a database that has auto_vacuum, some of whose pages SQLite writes back without a look at them, so that the damage would come into its files: give 522, or make the test's database without PRAGMA auto_vacuum"
    )
  }
}

private func howToGet(_ extendedCode: Int32) -> String {
  switch extendedCode {
  case 779:
    "give one of the two. An index that lacks an entry is found only by a write that takes the entry out, and has to be damaged in the file: close the database, write other bytes of the same length over a key where the index has it, open it anew, and delete the row of that key"
  case 267:
    "give one of the two. A full-text index that does not fit its table needs no damage: make it with content='t' over a table t, fill it by INSERT INTO f(f) VALUES('rebuild'), delete a row of t, and run INSERT INTO f(f, rank) VALUES('integrity-check', 1) in a write, which throws 267 and leaves db.damageMet nil"
  default:
    "give one of the two. For the error of a call with another code, without a database that has met it, call errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:)"
  }
}
