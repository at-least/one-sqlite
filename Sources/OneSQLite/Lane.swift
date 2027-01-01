// Threads pulling from one place, not an actor on a custom executor: a job is a whole synchronous transaction, so an actor
// adds only a second queue, and a pool with no checkout step leaks no connection when its caller is cancelled.
import Dispatch
import Foundation
import Synchronization

/// What became of a connection, once its thread touches it no more.
enum EndOfAConnection: Sendable {
  /// `givenUp`: why SQLite was kept from copying the log and deleting it, and nil where nothing was against that.
  case closed(givenUp: SQLiteReasonToKeepTheLog?)
  /// Until the process ends, with its files.
  case staysOpen(SQLiteReasonToKeepTheLog)
}

final class Lane: Sendable {
  /// What a thread runs on a connection: a call, which gives what tells its caller, for the lane to run once the call is off `callsUnderWay`.
  typealias Run = @Sendable (Connection) -> TellingTheCaller?

  /// What tells a call's caller that its call ended. The lane runs it once the call is off `callsUnderWay`, and never before: a caller that
  /// has its answer finds no call of its own under way, so a `close(waitingAtMost: .zero)` made right after the call's `await` closes, as its
  /// documentation says, and is not told `.stillOpenAsCallsRun` for a call that ended. Nil where the caller was told already, by a refusal.
  typealias TellingTheCaller = @Sendable () -> Void

  private struct State {
    /// The calls that wait for a thread, but for those in `jobsBeforeOrdinary`, in the order called. No number bounds the two and
    /// none is refused for their count: each has a caller that waits for it, so there are as many as the program has calls under
    /// way. One whose caller was cancelled, or whose limit passed, stays until its turn as an empty `Job`: its body went as its
    /// caller was told. So the empty ones alone can outnumber the callers, as where `jobsBeforeOrdinary` is never empty for long.
    var ordinaryJobs = FirstInFirstOut<Run>()
    /// The writes called with `SQLiteWriteTurn.beforeOrdinaryWritesThatWait`, in the order called: none of `ordinaryJobs` is
    /// taken while one waits here, however long that is.
    var jobsBeforeOrdinary = FirstInFirstOut<Run>()
    /// False while a close waits here for the calls made before it, and once the lane is closed.
    var takesCalls = true
    var isClosed = false
    /// Set where a caller said so, and never taken back: otherwise the connection that writes stays open where a file is lost.
    var givesUpLostFiles = false
    /// The number of each call that a thread runs now, by the order in which the threads took them: no more than there are threads. A
    /// thread takes the number of its call off before it tells the caller (`TellingTheCaller`), so a caller that has its answer finds none
    /// under way here.
    var callsUnderWay: Set<UInt64> = []
    var callsTaken: UInt64 = 0
    var hasNoCall: Bool {
      callsUnderWay.isEmpty && ordinaryJobs.isEmpty && jobsBeforeOrdinary.isEmpty
    }
    /// Called by the thread that ends the last call, each time that none is left. Nil where no close waits.
    var whenNoCallIsLeft: (@Sendable () -> Void)?
    var openConnections: Int
    /// Those that no thread has taken yet: each thread takes one as it first wakes.
    var withoutAThread: [Connection]
    /// Of the connections that a thread has ended, one each.
    var ends: [EndOfAConnection] = []
    /// Of the lane of the connection that writes, once it is closed and until its end is over: its number in `EndsOfDatabases`.
    var numberOfItsEnd: UInt64?
    /// Set by a close whose caller is told what became of each connection, so that nothing is said on the standard error.
    var isTheEndToldToACaller = false
    var awaitingClose: [CheckedContinuation<Void, Never>] = []
  }

  // one-owner: outside-the-process: a connection of SQLite's takes one user at a time, its thread, which stands outside Swift's tasks and can await nothing: the calls and the connections that wait for a thread wait here
  private let queue: Mutex<State>
  // one-owner: outside-the-process: a connection of SQLite's takes one user at a time, its thread, which stands outside Swift's tasks and can await nothing: it sleeps here until a call comes, or the end
  private let ready = DispatchSemaphore(value: 0)
  let threadCount: Int
  /// Given to the lane of the connection that writes, the only one that can stay open, so that a test can ask for it after the program let it go.
  private let placeOfTheDatabase: EndsOfDatabases.Place?

  /// The connections are its own from here on. Nothing touches one before a thread has it, and `takeBack()` gives them back
  /// until the first call.
  init(
    _ connections: sending [Connection], notingTheEndOf database: EndsOfDatabases.Place? = nil
  ) {
    placeOfTheDatabase = database
    threadCount = connections.count
    queue = Mutex(State(openConnections: connections.count, withoutAThread: connections))
  }

  /// A thread for each connection. Where it throws, some may run, which `takeBack()` ends.
  func start(named name: String) throws(ThreadRefused) {
    for i in 0..<threadCount {
      // SQLite recurses on deep expressions and triggers: a main thread's stack, not a secondary one's 512 KiB
      try SystemThread.start(named: "\(name) \(i)", stackSize: 8 << 20) { [self] in
        ready.wait()
        // none where the open went no further, and took them back
        guard let connection = takeConnection() else { return }
        serve(connection)
      }
    }
  }

  /// The compiler takes a connection that stays in the state for one that was given away too, so it is taken out in the very
  /// call that gives it.
  private func takeConnection() -> sending Connection? {
    queue.withLock { $0.withoutAThread.popLast() }
  }

  /// For an open that goes no further, before any call: all connections, and its threads end.
  func takeBack() -> sending [Connection] {
    let connections = queue.withLock { state in
      let all = state.withoutAThread
      state.withoutAThread = []
      return all
    }
    guard connections.count == threadCount else {
      fatalError(
        "a fault of OneSQLite: an open that goes no further found \(connections.count) of the \(threadCount) connections of a lane without a thread, wanted all; look at SQLiteDatabase.init, which gives a lane no call before all its threads were started"
      )
    }
    for _ in 0..<threadCount { ready.signal() }
    return connections
  }

  func stopTakingCalls() { queue.withLock { $0.takesCalls = false } }

  /// Of a lane that is not closed: after a close that left the database open.
  func takeCallsAgain() { queue.withLock { $0.takesCalls = true } }

  /// Heeded by each connection that has not begun to close.
  func giveUpLostFiles() { queue.withLock { $0.givesUpLostFiles = true } }

  /// For a test that makes an order happen: how many calls wait for a thread now, and whether what is lost is given up.
  var stateNow: (callsThatWait: Int, givesUpLostFiles: Bool) {
    queue.withLock { ($0.ordinaryJobs.count + $0.jobsBeforeOrdinary.count, $0.givesUpLostFiles) }
  }

  /// The calls that run now, by their numbers, for `stillRuns(anyOf:)`: not those that wait for a thread.
  var callsUnderWay: Set<UInt64> { queue.withLock { $0.callsUnderWay } }

  func stillRuns(anyOf calls: Set<UInt64>) -> Bool {
    queue.withLock { !$0.callsUnderWay.isDisjoint(with: calls) }
  }

  /// Whether every call taken has ended. After `stopTakingCalls()` none is taken any more, so it stays true then.
  var hasNoCall: Bool { queue.withLock { $0.hasNoCall } }

  /// `tell` is called on the thread that ends the last call, and takes the place of the one given before. It is not called for calls that
  /// have ended by now: whoever gives it looks at `hasNoCall` after that.
  func whenNoCallIsLeft(_ tell: (@Sendable () -> Void)?) {
    queue.withLock { $0.whenNoCallIsLeft = tell }
  }

  /// What `work` gives on a connection's thread, once every call taken before has had its turn. No cancellation reaches it, and
  /// it runs also where the lane takes no calls. Nil where the lane is closed.
  func afterTheCalls<T: Sendable>(_ work: @escaping @Sendable (Connection) -> T) async -> T? {
    await withCheckedContinuation { continuation in
      let isTaken = queue.withLock { state in
        guard !state.isClosed else { return false }
        state.ordinaryJobs.append { connection in
          connection.beginACall(toldTo: nil)
          let answer = work(connection)
          return { continuation.resume(returning: answer) }
        }
        return true
      }
      if isTaken { ready.signal() } else { continuation.resume(returning: nil) }
    }
  }

  func close() { close(tellingACaller: false) }

  private func close(tellingACaller isTold: Bool) {
    let isFirstClose = queue.withLock { state in
      guard !state.isClosed else { return false }
      (state.isClosed, state.takesCalls, state.isTheEndToldToACaller) = (true, false, isTold)
      // in this lock, as its thread can close the connection as soon as it is free
      state.numberOfItsEnd = placeOfTheDatabase.map(EndsOfDatabases.ofThisProcess.begin(at:))
      return true
    }
    if isFirstClose { for _ in 0..<threadCount { ready.signal() } }
  }

  /// What became of each connection, once all have ended. A connection that stays open says nothing on the standard error.
  func closeAndLearnTheEnds() async -> [EndOfAConnection] {
    close(tellingACaller: true)
    await waitForTheEndOfTheConnections()
    return queue.withLock(\.ends)
  }

  /// `close()`, waited for: for a test, which has no other way to see the end of a database that was let go.
  func closeAndWait() async {
    close()
    await waitForTheEndOfTheConnections()
  }

  private func waitForTheEndOfTheConnections() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let alreadyClosed = queue.withLock { state in
        if state.openConnections == 0 { return true }
        state.awaitingClose.append(continuation)
        return false
      }
      if alreadyClosed { continuation.resume() }
    }
  }

  /// What the package does on the connection around a call's body, which waits outside meanwhile: so a caller that is
  /// cancelled, or whose limit passes, while `begin` waits for another program's lock goes on at once, and its body never runs.
  /// The wait ends then too, for the calls behind it: nothing but `begin` is under way, so no write that has begun is ended by it.
  struct Frame: Sendable {
    let begin: @Sendable (Connection) throws -> Void
    /// Run where the body returned and no loss or damage was found by then, and nil for a call that checks nothing: what a transaction has to
    /// hold before its commit, where that reads the file. The files are looked at once more after it, as it can take long.
    var check: (@Sendable (Connection) throws -> Void)?
    /// Run where the body, and the check, returned. No limit of a read stops it: a statement that ends the transaction and is stopped halfway
    /// would leave it open.
    let commit: @Sendable (Connection) throws -> Void
    /// Run where `begin`, the body, `check` or `commit` threw, and where the caller went before its body could start.
    let undo: @Sendable (Connection) -> Void
    /// Run last, whatever happened, and before a caller that is still there goes on.
    let end: @Sendable (Connection) -> Void

    /// For work that is one call of SQLite's, or none, and so begins as its thread takes it.
    static let none = Frame(
      begin: { _ in }, commit: { _ in }, undo: { _ in }, end: { _ in })
  }

  /// `refusal`: nil for every call that goes on after a loss or damage.
  func perform<T: Sendable>(
    turn: SQLiteWriteTurn = .ordinary, within limit: ReadLimit? = nil, in frame: Frame = .none,
    unless refusal: RefusalByItsFiles? = nil, _ work: @Sendable (Connection) throws -> T
  ) async throws -> T {
    // here, in the caller's task: a connection's thread stands outside it. Nil in every program
    let listener = LockWaitListener.ofThisTask
    listener?.aCallIsMade()
    // the job holds `work` only until it runs or is refused, both before the caller resumes: it never escapes
    return try await withoutActuallyEscaping(work) { work in
      let job = Job(work)
      let timer = limit.map { limit in
        Task {
          try await limit.waitUntilPassed()
          job.refuse(limit.neverStartedError)
          // again and again: SQLite forgets an interrupt that came just before a statement started
          while true {
            job.interrupt()
            try await Task.sleep(for: .milliseconds(10))
          }
        }
      }
      defer { timer?.cancel() }
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          guard job.arm(continuation) else { return }
          // a closed database says that it is closed, whatever else is known of it
          if let refused = refusal?.beforeTheBody(), takesCalls { return job.refuse(refused) }
          let isTaken = enqueue(turn) { connection in
            connection.beginACall(toldTo: listener)
            return job.run(on: connection, in: frame, unless: refusal)
          }
          if !isTaken { job.refuse(SQLiteError.closed) }
        }
      } onCancel: {
        job.refuse(CancellationError())
      }
    }
  }

  private var takesCalls: Bool { queue.withLock(\.takesCalls) }

  private func enqueue(_ turn: SQLiteWriteTurn, _ job: @escaping Run) -> Bool {
    let taken = queue.withLock { state in
      guard state.takesCalls else { return false }
      switch turn {
      case .ordinary: state.ordinaryJobs.append(job)
      case .beforeOrdinaryWritesThatWait: state.jobsBeforeOrdinary.append(job)
      }
      return true
    }
    if taken { ready.signal() }
    return taken
  }

  private enum Next {
    case job(Run, number: UInt64)
    case nothing
    case closed(givesUpLostFiles: Bool, isToldToACaller: Bool)
  }

  /// Called by a thread that `ready` has woken once, for the first of what it does here.
  private func serve(_ connection: Connection) {
    connection.putItsWatchOnThisThread()
    while true {
      let next: Next = queue.withLock {
        if let job = $0.jobsBeforeOrdinary.takeFirst() ?? $0.ordinaryJobs.takeFirst() {
          $0.callsTaken += 1
          $0.callsUnderWay.insert($0.callsTaken)
          return .job(job, number: $0.callsTaken)
        }
        return $0.isClosed
          ? .closed(
            givesUpLostFiles: $0.givesUpLostFiles, isToldToACaller: $0.isTheEndToldToACaller)
          : .nothing
      }
      switch next {
      case .job(let run, let number):
        let telling = run(connection)
        // off the count before the caller is told, which may close at once with a bound that has passed and is to find nothing under way
        let tell = queue.withLock { state in
          state.callsUnderWay.remove(number)
          return state.hasNoCall ? state.whenNoCallIsLeft : nil
        }
        telling?()
        tell?()
      case .nothing: break
      case .closed(givesUpLostFiles: true, _):
        tellThatAConnectionHasEnded(.closed(givenUp: connection.close()))
        return
      case .closed(givesUpLostFiles: false, let isToldToACaller):
        tellThatAConnectionHasEnded(
          connection.closeOrStayOpenWithLostFiles(isToldToACaller: isToldToACaller))
        return
      }
      ready.wait()
    }
  }

  private func tellThatAConnectionHasEnded(_ end: EndOfAConnection) {
    if let number = queue.withLock({ $0.numberOfItsEnd.take() }) {
      EndsOfDatabases.ofThisProcess.isOver(number, as: end)
    }
    let waiting = queue.withLock { state in
      state.ends.append(end)
      state.openConnections -= 1
      guard state.openConnections == 0 else { return [CheckedContinuation<Void, Never>]() }
      defer { state.awaitingClose = [] }
      return state.awaitingClose
    }
    for continuation in waiting { continuation.resume() }
  }
}

/// The work is dropped before the caller resumes, as `perform`'s `withoutActuallyEscaping` requires.
final class Job<T: Sendable>: Sendable {
  typealias Work = @Sendable (Connection) throws -> T

  private enum State {
    case made(Work)
    case queued(Work, CheckedContinuation<T, any Error>)
    case refusedEarly(any Error)
    /// Its body runs, on the connection that this stops.
    case running(Interrupter)
    /// Its caller was told, or its body has ended and its caller is about to be told.
    case finished
  }

  // one-owner: synchronous-caller: the onCancel of Swift's withTaskCancellationHandler refuses the job, and is called wherever the task is cancelled, may await nothing, and may run beside the thread of the job's connection
  private let state: Mutex<State>

  init(_ work: @escaping Work) { state = Mutex(.made(work)) }

  /// False when the job was refused before: the caller has then been resumed with that error.
  func arm(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
    let refusal: (any Error)? = state.withLock { state in
      switch state {
      case .made(let work):
        state = .queued(work, continuation)
        return nil
      case .refusedEarly(let error):
        state = .finished
        return error
      case .queued, .running, .finished:
        fatalError(
          "a fault of OneSQLite: a call of the database was queued a second time (its Job is \(state)), wanted once; look at Lane.perform, which alone calls arm"
        )
      }
    }
    if let refusal { continuation.resume(throwing: refusal) }
    return refusal == nil
  }

  /// Refuses the job where its caller waits for it as it was made or is queued: nothing more is begun for it. Gives what tells the caller of
  /// `error`, for whoever called this to run. Nil where the caller was told already, or the body runs.
  func refuseWithoutTelling(_ error: any Error) -> Lane.TellingTheCaller? {
    state.withLock { state in
      switch state {
      case .made:
        state = .refusedEarly(error)
        return nil
      case .queued(_, let continuation):
        state = .finished
        return { continuation.resume(throwing: error) }
      case .refusedEarly, .running, .finished: return nil
      }
    }
  }

  /// `refuseWithoutTelling(_:)`, and the caller told at once: by a caller that is cancelled or past its limit, from its own task, and by a lane
  /// that takes no call. None of them is a call a thread runs, so the lane's count is not theirs to take it off; a job that a thread has taken
  /// and whose `begin` waits for a lock stays on the count until the thread has undone and ended its frame, with the connection until then.
  func refuse(_ error: any Error) { refuseWithoutTelling(error)?() }

  /// Stops the statement that the body runs, and does nothing where none runs. Once the body has ended the connection is the
  /// package's own again, then another call's, and closed at last: none of these is stopped, as the lock is held while the
  /// interrupt is sent.
  func interrupt() {
    state.withLock { state in
      if case .running(let interrupter) = state { interrupter.interrupt() }
    }
  }

  /// The job stays `queued` while the frame begins, and is taken only then: until its body runs it can be refused. Gives what tells the
  /// caller, for the lane to run once the call is off its count (`Lane.TellingTheCaller`). Nil where the caller was told already, by a refusal.
  func run(
    on connection: Connection, in frame: Lane.Frame, unless refusal: RefusalByItsFiles?
  ) -> Lane.TellingTheCaller? {
    guard isQueued else { return nil }
    if let refused = refusal?.beforeTheBody() { return self.refuseWithoutTelling(refused) }
    var endedTheWait: SQLiteError?
    do {
      // here alone: once the body runs, its caller waits for its end, and so does each wait for a lock
      try connection.waitingForLocks(
        onlyWhile: {
          endedTheWait = refusal?.beforeTheBody()
          return self.isQueued && endedTheWait == nil
        },
        { try frame.begin(connection) })
      // met while it began, by a call on another connection
      if let refused = refusal?.beforeTheBody() { throw refused }
    } catch {
      frame.undo(connection)
      frame.end(connection)
      return self.refuseWithoutTelling(
        refusal?.inPlaceOfTheErrorOfTheBegin(error, whoseWaitWasEndedBy: endedTheWait) ?? error)
    }
    var work: Work?
    let continuation: CheckedContinuation<T, any Error>? = state.withLock { state in
      guard case .queued(let queuedWork, let continuation) = state else { return nil }
      work = queuedWork
      state = .running(connection.interrupter)
      return continuation
    }
    guard let continuation else {
      frame.undo(connection)
      frame.end(connection)
      return nil
    }
    let returned = Result<T, any Error> {
      guard let work else {
        fatalError(
          "a fault of OneSQLite: a queued call of the database had no body to run; look at Job.run, which takes the body with the continuation"
        )
      }
      return try work(connection)
    }
    work = nil
    // before the frame goes on with the connection, which no interrupt is to meet
    state.withLock { $0 = .finished }
    let result = Result<T, any Error> {
      if let error = refusal?.after(.statement, on: connection, whichThrew: returned.error) {
        throw error
      }
      let value = try returned.get()
      if let check = frame.check {
        let checked = Result<Void, any Error> { try check(connection) }
        if let error = refusal?.after(.foreignKeyCheck, on: connection, whichThrew: checked.error) {
          throw error
        }
        try checked.get()
      }
      try frame.commit(connection)
      return value
    }
    if case .failure = result { frame.undo(connection) }
    frame.end(connection)
    return { continuation.resume(with: result) }
  }

  /// False once it was refused: nothing is begun for it, and what has begun waits for no lock any more.
  private var isQueued: Bool {
    state.withLock { state in
      if case .queued = state { return true }
      return false
    }
  }
}

extension Result {
  fileprivate var error: Failure? {
    if case .failure(let error) = self { error } else { nil }
  }
}
