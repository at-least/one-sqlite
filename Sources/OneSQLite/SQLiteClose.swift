/// What `db.close()` did. It is no error, as a `try` would only pass it on and the program end over it, and the compiler tells a
/// call that drops it.
public enum SQLiteClose: Hashable, Sendable {
  /// Nothing of the database is open here any more. It is the answer also where another call gave lost files up, as
  /// `closeGivingUpLostFiles()` says.
  case closed
  /// The database is open as before and takes calls, and nothing was looked for, closed, copied or deleted, as calls made before were still
  /// under way when the bound of `db.close(waitingAtMost:)` had passed. `db.close()` never gives it. Where another close waits for the same
  /// calls, a call throws `SQLiteError.closed` until none does.
  case stillOpenAsCallsRun
  /// **The database is open as before, and nothing was copied or deleted**, as files of it are lost, or were and are at their paths
  /// again: it is what `db.lossMet` says. This program may be the last to have the rows. It does not end, and goes by README's "Watch the files
  /// of an open database". Once that has saved the rows, `db.closeGivingUpLostFiles()` closes it.
  case stillOpen(lossMet: SQLiteLossMet)
  /// The database is open as before too, as the system did not say whether a file is lost: what is at the path of one of the three, or how
  /// long the database's file is. It comes only where no look has found one lost, this one's of the other files neither: `db.lossMet` is nil, and
  /// where it is not, the answer is `stillOpen`. The error is what `db.lostFiles()` throws then. A close after a look that was answered closes
  /// the database. A second call right after this one mostly meets the same, so none is made: the program
  /// counts a file as one that may be lost. One that is told to end does so by the `end` of README's "Watch the files of an open database".
  /// One that runs on tells a person, keeps the database open, and calls `db.close()` again only once `db.lostFiles()` has answered.
  case stillOpenAsTheLookFailed(SQLiteError)
  /// The database is open as before too, and nothing was copied or deleted, as a call on it has met a damaged file, which `db.lostFiles()` does not
  /// tell. A loss that was met besides is in `db.lossMet`. `SQLiteDatabase.emptyWriteAheadLog()` says what counts as that and what the database does
  /// from then on. The error is the one that it throws then, with the step `close`. Every later close answers so too. The program does not end, and
  /// does what README's "Watch the files of an open database" says of one that met damage. Once that has saved the rows,
  /// `db.closeGivingUpLostFiles()` closes it.
  case stillOpenAsAFileIsDamaged(SQLiteError)
  /// **The database takes no call any more, and the connection that writes keeps its files open until the process ends**: a file was lost,
  /// damage was met or the system did not answer after the look of the close had found nothing, while the connections closed. That
  /// connection copied and deleted nothing. This program may be the last to have the rows: it does not end, and takes them out of the files that it
  /// has open, by README's "Take a deleted file out of a program on Linux". What the memory of the database alone had is gone. Every later close
  /// answers the same, and none closes it. No line on the standard error says it, as the caller is told here.
  case takesNoCallsAndKeepsItsFilesOpen(SQLiteReasonToKeepTheLog)

  /// The answer of a close whose look found `why`, with the database open as before.
  init(stillOpenFor why: SQLiteReasonToKeepTheLog) {
    self =
      switch why {
      case .aFileIsDamaged(let error): .stillOpenAsAFileIsDamaged(error)
      case .aFileWasLost(let met): .stillOpen(lossMet: met)
      case .theLookFailed(let error): .stillOpenAsTheLookFailed(error)
      }
  }
}
