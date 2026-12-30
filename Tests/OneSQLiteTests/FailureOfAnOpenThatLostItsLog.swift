@testable import OneSQLite

extension SQLiteFailure {
  /// As a refused open makes it of its own failure, where it lost its log and nothing else.
  func ofAnOpenThatLost(_ lostLog: SQLiteLostLog) -> SQLiteFailure {
    ofAnOpenWhoseFilesChanged(
      saying: lostLog.words,
      files: SQLiteFilesOfARefusedOpen(
        lost: [SQLiteLostFile(.log, path: lostLog.path, loss: .replaced)]), lostLog: lostLog)
  }
}
