import CSQLite
import Foundation

/// What OneSQLiteTesting makes an error of that no call threw. It alone calls these, and refuses first what no call can throw: the words
/// are made here by the same texts as those of a real one.
extension SQLiteError {
  /// `message` is SQLite's own where it is nil, or the package's where it says something else there. `copy`: the path given to
  /// `db.writeCopy(to:)`.
  package static func ofNoCall(
    _ extendedCode: Int32, message: String?, at step: SQLiteStep, sql: String, copy: String?,
    busyTimeout: Duration, log: String
  ) -> SQLiteError {
    let code = extendedCode & 0xff
    let own: String? =
      switch step {
      case .emptyWriteAheadLog where code == SQLITE_BUSY:
        Connection.whatHeldTheLog(through: busyTimeout)
      case .emptyWriteAheadLog where DamageMet.isOfTheFile(extendedCode):
        DamageMet.words(DamageMet.nothingCopied, by: extendedCode)
      // the words of a call that is refused by damage which is known, and not SQLite's for damage met in the BEGIN or the COMMIT itself: a
      // program gets the first far more often
      case .beginRead where DamageMet.isOfTheFile(extendedCode),
        .beginWrite where DamageMet.isOfTheFile(extendedCode),
        .commit where DamageMet.isOfTheFile(extendedCode),
        .endRead:
        DamageMet.words(step.whatWasNotDone, by: extendedCode)
      case .close: DamageMet.words(DamageMet.nothingClosed, by: extendedCode)
      case .writeCopy where extendedCode == SQLiteFailure.folderNotSynced:
        NewCopy.Refusal(folderNotSynced: EIO).words
      case .writeCopy where code == SQLITE_CANTOPEN:
        copy.map { NewCopy.Refusal.folderNotOpened($0, errno: ENOENT).words }
      case .writeCopy where code == SQLITE_MISUSE: copy.map { NewCopy.Refusal.taken($0).words }
      case .writeCopy where extendedCode == SQLITE_IOERR | 2 << 8: Connection.pagesAreGone
      default: nil
      }
    let failure = SQLiteFailure(
      code: code, extendedCode: extendedCode,
      message: message ?? own ?? SQLiteFailure.wordsOfSQLite(for: extendedCode), sql: sql,
      step: step, busyTimeout: busyTimeout, log: log)
    if let copy {
      let isThere = extendedCode == SQLiteFailure.folderNotSynced
      return .cannotWriteCopy(path: copy, isThere ? failure.ofACopyThatIsThere() : failure)
    }
    return switch code {
    case SQLITE_BUSY: .busy(failure)
    case SQLITE_CONSTRAINT: .constraint(failure)
    default: .failed(failure)
    }
  }

  /// Of an open that SQLite refused by this code.
  package static func ofNoOpen(
    _ path: String, _ extendedCode: Int32, message: String?, busyTimeout: Duration, log: String
  ) -> SQLiteError {
    .cannotOpen(
      path: path, log: log,
      SQLiteFailure(
        code: extendedCode & 0xff, extendedCode: extendedCode,
        message: message ?? SQLiteFailure.wordsOfSQLite(for: extendedCode), sql: "", step: .open,
        busyTimeout: busyTimeout, log: log))
  }

  /// Of an open that saw the one file `lost` go, and `writes` where that is its log. `code` is of what else refused it.
  package static func ofNoOpen(
    _ path: String, thatLost lost: SQLiteLostFile, writes: SQLiteLostLog.Writes?,
    besides code: Int32?, busyTimeout: Duration, log: String
  ) -> SQLiteError {
    let lostLog = writes.map { SQLiteLostLog(path: log, writes: $0) }
    let files = SQLiteFilesOfARefusedOpen(lost: [lost])
    let met =
      switch lost.kind {
      case .database: Connection.itsFileIsGone
      case .log: SQLiteLostLog.met(beside: "the file")
      case .sharedMemory: Connection.itsSharedMemoryIsLost
      }
    let words = SQLiteLostLog.words(
      ofWhatWasMet: met, log: log,
      then: lostLog.map { [$0.whatBecameOfTheWrites(of: "the file")] } ?? [])
    guard let code else {
      return Connection.refusedAsItsFilesChanged(
        path, log: log, saying: words, files: files, busyTimeout: busyTimeout, lostLog: lostLog)
    }
    let other = SQLiteFailure(
      code: code & 0xff, extendedCode: code, message: SQLiteFailure.wordsOfSQLite(for: code),
      sql: "", step: .open, busyTimeout: busyTimeout, log: log)
    return .cannotOpen(
      path: path, log: log,
      other.ofAnOpenWhoseFilesChanged(saying: words, files: files, lostLog: lostLog))
  }
}

extension SQLiteFailure {
  /// `sqlite3_errstr` has one text for all kinds of a constraint, and a call has another for this one.
  fileprivate static func wordsOfSQLite(for extendedCode: Int32) -> String {
    extendedCode == SQLITE_CONSTRAINT | 3 << 8
      ? "FOREIGN KEY constraint failed" : unsafe String(cString: sqlite3_errstr(extendedCode))
  }
}
