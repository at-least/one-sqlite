/// The one owner of a database's closes: at most one is under way, and each call made meanwhile joins it and is given its answer, or at
/// its own bound the answer that calls still run.
actor Closing {
  private enum State {
    /// The database takes calls.
    case open
    /// It takes none, and those made before have not all ended.
    case waitsForTheCalls
    /// They have ended. The look, and the close where nothing is against it, go to their end from here on, whatever bound passes.
    case looks
    /// `kept`: for each later `closeGivingUpLostFiles()`.
    case ended(SQLiteClose, kept: SQLiteReasonToKeepTheLog?)
  }

  /// Of one call of the close that is under way.
  private struct Caller {
    let continuation: CheckedContinuation<SQLiteClose, Never>
    /// Nil where the call has no bound.
    let timer: Task<Void, any Error>?
  }

  private let writer: Lane
  private let readers: Lane
  private var state = State.open
  /// As many as the program has closes under way: each has a caller that waits for it.
  private var callers: [UInt64: Caller] = [:]
  private var callsMade: UInt64 = 0
  private var givesUpLostFiles = false

  init(writer: Lane, readers: Lane) {
    self.writer = writer
    self.readers = readers
  }

  /// The numbers of the calls that wait, in the order made: for a test that lets the bound of one pass.
  var callersNow: [UInt64] { callers.keys.sorted() }

  /// By `Lane.hasNoCall` of each lane: a call is counted until its thread has ended it on the connection, and no longer, as the thread
  /// takes it off the count before it tells its caller. So a bound that has passed, as `.zero`, is told that calls run only where one runs on
  /// a connection or waits for its thread, never for one whose caller has its answer.
  private var haveTheCallsEnded: Bool { readers.hasNoCall && writer.hasNoCall }

  /// `bound`: of the wait for the calls under way, and nil for one without.
  func close(within bound: ReadLimit?) async -> SQLiteClose {
    switch state {
    case .ended(let answer, _): return answer
    case .open:
      // a close that only asks refuses no call of others for it. A call that comes right after this look is met below
      if let bound, bound.hasPassed, !haveTheCallsEnded { return .stillOpenAsCallsRun }
      writer.stopTakingCalls()
      readers.stopTakingCalls()
      state = .waitsForTheCalls
      for lane in [writer, readers] {
        lane.whenNoCallIsLeft { Task { await self.goOnIfTheCallsHaveEnded() } }
      }
    case .waitsForTheCalls, .looks: break
    }
    return await withCheckedContinuation { continuation in
      callsMade += 1
      let number = callsMade
      let timer = bound.map { bound in
        Task {
          try await bound.waitUntilPassed()
          self.theBoundPassed(of: number)
        }
      }
      callers[number] = Caller(continuation: continuation, timer: timer)
      goOnIfTheCallsHaveEnded()
      if let bound, bound.hasPassed { theBoundPassed(of: number) }
    }
  }

  /// Every connection that has not looked by now gives up what is lost, those of a close that is under way too.
  func closeGivingUpLostFiles() async -> SQLiteReasonToKeepTheLog? {
    givesUpLostFiles = true
    writer.giveUpLostFiles()
    readers.giveUpLostFiles()
    let answer = await close(within: nil)
    guard case .ended(_, let kept) = state else {
      fatalError(
        "a fault of OneSQLite: a close that gives lost files up ended with \(answer) and the database open, wanted it closed; look at Closing.lookAndClose(), which heeds givesUpLostFiles"
      )
    }
    return kept
  }

  /// Called for each end of a lane's last call, for each close that joins, and for each bound that passes: whoever comes first after the end
  /// of all calls begins the look.
  private func goOnIfTheCallsHaveEnded() {
    guard case .waitsForTheCalls = state, haveTheCallsEnded else { return }
    state = .looks
    tellNothingOfTheCalls()
    Task { await lookAndClose() }
  }

  private func tellNothingOfTheCalls() {
    for lane in [writer, readers] { lane.whenNoCallIsLeft(nil) }
  }

  /// Nothing where the look has begun: its answer comes. The calls can have ended with nobody here told of it yet, which is no reason to say
  /// that they run.
  func theBoundPassed(of number: UInt64) {
    goOnIfTheCallsHaveEnded()
    guard case .waitsForTheCalls = state, let caller = callers.removeValue(forKey: number) else {
      return
    }
    caller.timer?.cancel()
    if callers.isEmpty {
      tellNothingOfTheCalls()
      takeCallsAgain()
    }
    // after the database takes calls again, as the caller may make one at once
    caller.continuation.resume(returning: .stillOpenAsCallsRun)
  }

  private func lookAndClose() async {
    let looked = await writer.afterTheCalls { $0.whyACloseLeavesItOpen() }
    // no `await` between this look at `givesUpLostFiles` and the end: a call that gives the files up comes before it, and is heeded, or
    // after the database takes calls again, and begins a close of its own
    if !givesUpLostFiles {
      switch looked {
      case .some(nil): break
      case .some(let why?):
        takeCallsAgain()
        return answer(SQLiteClose(stillOpenFor: why))
      case nil:
        fatalError(
          "a fault of OneSQLite: a close found the lane of the writer closed, wanted it open; look at Closing, which alone closes it before the database is let go"
        )
      }
    }
    // the writer last, as the last to close copies the log
    _ = await readers.closeAndLearnTheEnds()
    let ends = await writer.closeAndLearnTheEnds()
    guard ends.count == 1, let end = ends.first else {
      fatalError(
        "a fault of OneSQLite: the lane of the writer told of the end of \(ends.count) connections, wanted 1; look at Lane.closeAndLearnTheEnds()"
      )
    }
    switch end {
    case .closed(let givenUp):
      state = .ended(.closed, kept: givenUp)
      answer(.closed)
    case .staysOpen(let why):
      state = .ended(.takesNoCallsAndKeepsItsFilesOpen(why), kept: why)
      answer(.takesNoCallsAndKeepsItsFilesOpen(why))
    }
  }

  private func takeCallsAgain() {
    state = .open
    writer.takeCallsAgain()
    readers.takeCallsAgain()
  }

  private func answer(_ answer: SQLiteClose) {
    let all = callers.values
    callers = [:]
    for caller in all {
      caller.timer?.cancel()
      caller.continuation.resume(returning: answer)
    }
  }
}
