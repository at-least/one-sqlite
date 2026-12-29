import CSQLite
import Synchronization

/// Whether a call on a database, by any of its connections, has met a damaged file: the one place where that is kept, from the open of the
/// database to its end. Nothing takes it away, as what a connection has in its memory and what the log holds can be the last of the rows for as
/// long as the database is open. A database whose file was mended is opened anew.
///
/// SQLite itself tells of the damage, through the `csqlite_watch` of each connection, before the read that met it lets go of the log. So whoever has
/// waited for that read finds it here. SQLite does not say which file it found malformed, and what is not known to be of another file counts: a
/// mark too many leaves the log where it is, and one that is missing can cost its rows.
package final class DamageMet: Sendable {
  // one-owner: synchronous-caller: SQLite tells of damage from inside its calls, on the thread of whichever connection met it, and asks on the writer's whether it may copy the log: neither can await an owner
  private let firstCode = Atomic<Int32>(SQLITE_OK)

  /// The extended code that was met first, and nil where none was.
  var extendedCode: Int32? {
    let code = firstCode.load(ordering: .acquiring)
    return code == SQLITE_OK ? nil : code
  }

  /// `code`: whatever SQLite tells of.
  func note(_ code: Int32) {
    guard Self.isOfTheFile(code) else { return }
    _ = firstCode.compareExchange(
      expected: SQLITE_OK, desired: code, ordering: .acquiringAndReleasing)
  }

  /// Those of `SQLiteFailure.isOfDamagedFiles` but SQLITE_CORRUPT_VTAB (267): a full-text index that does not fit its table is mended by a write,
  /// in a file that may be whole. Where that file is damaged SQLite tells of the page too, by its own code.
  package static func isOfTheFile(_ extendedCode: Int32) -> Bool {
    SQLiteFailure.isOfDamagedFiles(extendedCode) && extendedCode != SQLITE_CORRUPT | 1 << 8
  }

  /// The error of what was met first, and nil where nothing was. `what` was not done for it, and is nil for a question that was to do nothing.
  func error(
    at step: SQLiteStep, _ what: String?, busyTimeout: Duration, log: String
  ) -> SQLiteError? {
    guard let code = extendedCode else { return nil }
    return .failed(
      SQLiteFailure(
        code: code & 0xff, extendedCode: code, message: Self.words(what, by: code), sql: "",
        step: step, busyTimeout: busyTimeout, log: log))
  }

  /// For the message of a failure, as `error(at:_:busyTimeout:log:)` has `what`.
  static func words(_ what: String?, by extendedCode: Int32) -> String {
    (what.map { "\($0), as " } ?? "")
      + "a call on this database has met a damaged file: \(unsafe String(cString: sqlite3_errstr(extendedCode)))"
  }

  static let nothingCopied = "nothing was copied into the file, and the log was not cut"
  static let copiedAndNotCut =
    "the log may have been copied into the file before that, in whole or in part, and was not cut"
  static let nothingClosed = "nothing was closed, copied or deleted"
  /// Of a connection's own end, before which others were closed.
  static let nothingCopiedOrDeleted = "nothing was copied or deleted"
}

/// The `csqlite_watch` of the connection that this thread alone uses, taken off it while SQLite works there for another connection: an open is no
/// async call, so one in the body of a read or a write runs on the thread of the connection that the body has. SQLite's error log names no
/// connection, and what it says of another file would mark that connection's database for good.
///
/// Whatever makes a `Connection` and does not give it a lane's thread takes the watch off first, and puts it back once that connection is closed
/// or given away: `SQLiteDatabase.init`, and what OneSQLiteTesting runs on a connection of its own.
@safe struct WatchOfThisThread {
  private let watch: UnsafeMutablePointer<csqlite_watch>?

  /// Nothing is told to anybody from here on, on this thread.
  static func takeOff() -> WatchOfThisThread {
    unsafe WatchOfThisThread(watch: csqlite_watch_on_this_thread(nil))
  }

  func putBack() { _ = unsafe csqlite_watch_on_this_thread(watch) }
}
