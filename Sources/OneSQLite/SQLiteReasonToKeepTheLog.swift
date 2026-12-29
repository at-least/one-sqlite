/// Why a close of a database copied no log into the file and deleted none: `SQLiteDatabase.closeGivingUpLostFiles()` returns it for what
/// it gave up, and `SQLiteClose.takesNoCallsAndKeepsItsFilesOpen` has it.
public enum SQLiteReasonToKeepTheLog: Hashable, Sendable {
  /// A call on the database has met a damaged file. The error is as in `SQLiteClose.stillOpenAsAFileIsDamaged`. It comes before a loss: one that
  /// was met besides is in `db.lossMet`, which can be asked after the close too.
  case aFileIsDamaged(SQLiteError)
  /// A file of the database is lost, or was and is at its path again: what `db.lossMet` says.
  case aFileWasLost(lossMet: SQLiteLossMet)
  /// The system did not say whether a file is lost, and no look has found one lost: what `db.lostFiles()` throws then.
  case theLookFailed(SQLiteError)
}
