/// What `db.forgetLossMetOnAPersonsWord(_:)` did. It is no error, as the compiler tells a call that drops it.
public enum SQLiteForgetting: Hashable, Sendable {
  /// The database is as one that never lost a file, and `db.lossMet` is nil.
  case forgotten
  /// Nothing was forgotten, as these files are lost now, which is what `db.lostFiles()` says. `db.lossMet` has them by then too, with whatever
  /// was met before, and is what the person is shown.
  case notForgotten(lostNow: [SQLiteLostFile])
  /// Nothing was forgotten, though no file is lost now, as a look found a loss that the person has not judged: one that is in no look of
  /// the value that they were shown, or one that was met after the call was made. This is what `db.lossMet` has by now. They are shown it
  /// and judge it anew, before the call is made again with it.
  case lossFoundMeanwhile(SQLiteLossMet)
}
