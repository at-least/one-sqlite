import CSQLite
import Synchronization

/// Whether a call on a database, by any of its connections, has met a damaged file: the one place where that is kept, from the open of the
/// database to its end. Nothing takes it away, as what a connection has in its memory and what the log holds can be the last of the rows for as
/// long as the database is open. A database whose file was mended is opened anew.
///
/// SQLite itself tells of the damage, through the `csqlite_watch` of each connection, before the read that met it lets go of the log. So whoever has
/// waited for that read finds it here.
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

  /// `what` was not done, for the message of a failure.
  static func words(_ what: String, by extendedCode: Int32) -> String {
    "\(what), as a call on this database has met a damaged file: \(unsafe String(cString: sqlite3_errstr(extendedCode)))"
  }

  static let nothingCopied = "nothing was copied into the file, and the log was not cut"
  static let copiedAndNotCut =
    "the log may have been copied into the file before that, in whole or in part, and was not cut"
  static let nothingClosed = "nothing was closed, copied or deleted"
}
