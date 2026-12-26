/// The one owner of a database's closes: at most one is under way, and each call made meanwhile waits for it and is given its answer.
actor Closing {
  private let writer: Lane
  private let readers: Lane
  /// Kept once it has closed the database, for each later call. Nil before the first, and after one that left the database open.
  private var underWay: Task<SQLiteClose, Never>?
  private var givesUpLostFiles = false

  init(writer: Lane, readers: Lane) {
    self.writer = writer
    self.readers = readers
  }

  func close() async -> SQLiteClose {
    if let underWay { return await underWay.value }
    let one = Task { await closeOrLeaveOpen() }
    underWay = one
    return await one.value
  }

  /// Every connection that has not looked by now gives up what is lost, those of a close that is under way too.
  func closeGivingUpLostFiles() async {
    givesUpLostFiles = true
    writer.giveUpLostFiles()
    readers.giveUpLostFiles()
    _ = await close()
  }

  private func closeOrLeaveOpen() async -> SQLiteClose {
    writer.stopTakingCalls()
    readers.stopTakingCalls()
    await readers.callsHaveEnded()
    let looked = await writer.afterTheCalls { connection in
      Result { () throws(SQLiteError) in try connection.lostFiles() }
    }
    // no `await` between this look at `givesUpLostFiles` and the end: a call that gives the files up comes before it, and is heeded, or
    // after the database takes calls again, and begins a close of its own
    if !givesUpLostFiles {
      switch looked {
      case .success([]): break
      case .success(let lost): return leaveOpen(.stillOpen(lostFiles: lost))
      case .failure(let error): return leaveOpen(.stillOpenAsTheLookFailed(error))
      case nil:
        fatalError(
          "a fault of OneSQLite: a close found the lane of the writer closed, wanted it open; look at Closing, which alone closes it before the database is let go"
        )
      }
    }
    // the writer last, as the last to close copies the log
    await readers.closeAndWait()
    await writer.closeAndWait()
    return .closed
  }

  private func leaveOpen(_ answer: SQLiteClose) -> SQLiteClose {
    writer.takeCallsAgain()
    readers.takeCallsAgain()
    underWay = nil
    return answer
  }
}
