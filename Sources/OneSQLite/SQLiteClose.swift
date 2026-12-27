/// What `db.close()` did. It is no error, as a `try` would only pass it on and the program end over it, and the compiler tells a
/// call that drops it.
public enum SQLiteClose: Hashable, Sendable {
  /// Nothing of the database is open here any more.
  case closed
  /// **The database is open as before, and nothing was copied or deleted**, as these files of it are lost, which is what
  /// `db.lostFiles()` says: this program may be the last to have the rows. It does not end, and goes by README's "Watch the files
  /// of an open database". Once that has saved the rows, `db.closeGivingUpLostFiles()` closes it.
  case stillOpen(lostFiles: [SQLiteLostFile])
  /// The database is open as before too, as the system did not say whether a file is lost: the error is what `db.lostFiles()`
  /// throws then. A second call right after it meets the same, so none is made: the program counts a file as one that may be lost. One
  /// that is told to end does so by the `end` of README's "Watch the files of an open database". One that runs on tells a
  /// person, keeps the database open, and calls `db.close()` again only once `db.lostFiles()` has answered.
  case stillOpenAsTheLookFailed(SQLiteError)
  /// The database is open as before too, and nothing was copied or deleted, as a call on it has met a damaged file, which
  /// `db.lostFiles()` does not tell. `SQLiteDatabase.emptyWriteAheadLog()` says what counts as that and what the database does from
  /// then on. The error is the one that it throws then, with the step `close`. Every later close answers so too. The program does not
  /// end, and does what README's "Watch the files of an open database" says of one that met damage. Once that has saved the rows,
  /// `db.closeGivingUpLostFiles()` closes it.
  case stillOpenAsAFileIsDamaged(SQLiteError)
}
