/// What `db.forgetLossMetOnAPersonsWord()` did. It is no error, as the compiler tells a call that drops it.
public enum SQLiteForgetting: Hashable, Sendable {
  /// The database is as one that never lost a file, and `db.lossMet` is nil.
  case forgotten
  /// Nothing was forgotten, as these files are lost now, which is what `db.lostFiles()` says. `db.lossMet` names them too.
  case notForgotten(lostNow: [SQLiteLostFile])
  /// Nothing was forgotten, as another look found a file lost after the call was made, though none is lost now: the person has not judged that
  /// loss. This is what `db.lossMet` has by now. They judge it anew before the call is made again.
  case lossFoundMeanwhile(SQLiteLossMet)
}
