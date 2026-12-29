public import Dispatch
public import Foundation
public import OneSQLite
import Synchronization

public let packageRoot = URL(filePath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()

public func withScratch<T>(_ body: (URL) async throws -> T) async throws -> T {
  let folder = packageRoot.appending(path: ".build/test-scratch/\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  return try await body(folder)
}

/// False where the tests run as root, whom the system refuses nothing by the permissions of a file or of a folder. What only
/// such a refusal shows is then left out, and a line of the output names it, as `notHeld` has it, and says why.
public func permissionsBind(
  orSayNotHeld notHeld: String, file: String = #fileID, line: Int = #line
) -> Bool {
  guard geteuid() == 0 else { return true }
  print(
    "not held at \(file):\(line): \(notHeld): this process runs as root (user 0), whom no permission of a file or a folder refuses"
  )
  return false
}

/// The user of this process, whose files a test makes, as the words of a refusal have it: with a name where the system knows one.
public func ownUser() -> String {
  var entry = unsafe passwd()
  var found: UnsafeMutablePointer<passwd>?
  var room = [CChar](repeating: 0, count: 4096)
  // tests that run side by side ask it, and getpwuid gives each of them the same memory
  guard unsafe getpwuid_r(geteuid(), &entry, &room, room.count, &found) == 0,
    let name = unsafe found?.pointee.pw_name
  else { return "\(geteuid())" }
  return "`\(unsafe String(cString: name))` (\(geteuid()))"
}

public func freshDatabase(_ folder: URL) async throws -> SQLiteDatabase {
  try await withTableT(
    SQLiteDatabase(path: folder.appending(path: "test.db").path, file: .mustBeNew))
}

/// For a database whose call is to wait for a lock until the test ends that wait: give `longerThanPatience`. An open that
/// names none waits ten seconds, and the call would be refused where one step of the test lasts longer.
public func freshDatabase(_ folder: URL, busyTimeout: Duration) async throws -> SQLiteDatabase {
  try await withTableT(
    SQLiteDatabase(
      path: folder.appending(path: "test.db").path, file: .mustBeNew, busyTimeout: busyTimeout))
}

private func withTableT(_ db: SQLiteDatabase) async throws -> SQLiteDatabase {
  try await db.write { tx in
    try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
  }
  return db
}

public func rowCountOfT(in db: SQLiteDatabase) async throws -> Int64 {
  try await db.read { tx in try tx.oneValue("SELECT count(*) FROM \"t\"") }
}

/// What a reader has of it after a loss or damage too, by the call that README's steps read by.
public func rescuedRowCountOfT(in db: SQLiteDatabase) async throws -> Int64 {
  try await db.readToRescueRows { tx in try tx.oneValue("SELECT count(*) FROM \"t\"") }
}

/// Whether a call was refused as its database lost a file or met damage, and with which step.
public enum RefusalOfACall: Equatable {
  case byALoss(SQLiteStep)
  /// Also of the error of the statement that met it, whose step is `statement`.
  case byDamage(SQLiteStep, code: Int32)
  case none
}

/// What `call` throws beside the two is thrown on.
public func refusal(of call: () async throws -> Void) async throws -> RefusalOfACall {
  do {
    try await call()
    return .none
  } catch SQLiteError.filesAreLost(_, let step, _) {
    return .byALoss(step)
  } catch SQLiteError.failed(let failure) where failure.isOfDamagedFiles {
    return .byDamage(failure.step, code: failure.extendedCode)
  }
}

/// A write into the table of `freshDatabase(_:)` as a program makes it.
public func insertIntoT(_ x: Int, in db: SQLiteDatabase) async throws {
  try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
}

/// The numbers in the table of `freshDatabase(_:)`, read by an open of its own as `.mustExist`, which is closed again.
public func rows(ofDatabaseAt path: String) async throws -> [Int64] {
  let db = try SQLiteDatabase(path: path, file: .mustExist)
  let rows: [Int64] = try await db.read { tx in
    try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\"")
  }
  try await db.closeWithEveryFileThere()
  return rows
}

/// A database of one row, `x`, as a program that was killed leaves it: the row is in its log alone.
public func killedDatabase(_ name: String, holding x: Int, in folder: URL) async throws -> String {
  let (open, path) = (
    folder.appending(path: name + ".open").path, folder.appending(path: name).path
  )
  let db = try SQLiteDatabase(path: open, file: .mustBeNew)
  try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT")
  }
  try await db.emptyWriteAheadLog()
  try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
  for end in ["", "-wal"] {
    try FileManager.default.copyItem(atPath: open + end, toPath: path + end)
  }
  try await db.closeWithEveryFileThere()
  return path
}

/// A statement that counts to 10,000,000,000, which takes some minutes on a fast machine and more than `patience` on any: a
/// limit that stops it only once the system gives its timer a turn, long after it passed, still finds it running. It ends by
/// itself all the same, so one that nothing stops blocks no thread for good.
public let longCount: SQL =
  "WITH RECURSIVE \"c\" (\"n\") AS (SELECT 1 UNION ALL SELECT \"n\" + 1 FROM \"c\" WHERE \"n\" < 10000000000) SELECT count(*) AS \"n\" FROM \"c\""

/// The one length that every wait of the tests goes by. It is there to end a wait for what never comes, and has to be longer
/// than anything that is only slow: other programs may load the machine with many times the work that it has processors for,
/// and a few short programs, one after the other, have then lasted longer than 20 seconds. A long one costs nothing in a
/// run that passes, as no test there waits to its end: one that has to see a wait run out gives a short time of its own.
public let patienceInSeconds = 120

/// The longest a wait of this file lasts before it throws `NeverHappened`.
public let patience = DispatchTimeInterval.seconds(patienceInSeconds)

/// In place of `patience` for a program whose own work is long, as a compiler that many others run beside.
public let patienceForLongWork = DispatchTimeInterval.seconds(2 * patienceInSeconds)

/// For the wait of a database that a test holds to be ended by something else: a caller told only at its end is, by
/// `patience`, one that is never told.
public let longerThanPatience = Duration.seconds(2 * patienceInSeconds)

/// For `.timeLimit(.minutes(_:))`: a wait that never ends says by `patience` what it waited for and where, before the limit
/// stops its test with neither.
public let testLimitInMinutes = (2 * patienceInSeconds + 59) / 60

public func waitFor(
  _ semaphore: DispatchSemaphore, awaiting event: String,
  file: String = #fileID, line: Int = #line
) throws {
  if semaphore.wait(timeout: .now() + patience) != .success {
    throw NeverHappened(event, file: file, line: line)
  }
}

public final class Latch: Sendable {
  private let entered = DispatchSemaphore(value: 0)
  private let released = DispatchSemaphore(value: 0)
  private let isHeld = Mutex(false)

  @available(
    *, unavailable,
    message:
      "write holds.latch() inside withHolds { holds in … }, which releases it on each way out of the test"
  )
  public init() {}

  fileprivate init(ofHolds: Void) {}

  public func hold(file: String = #fileID, line: Int = #line) throws {
    isHeld.withLock { $0 = true }
    entered.signal()
    try waitFor(released, awaiting: "release() of the Latch held here", file: file, line: line)
  }

  public func waitEntered(file: String = #fileID, line: Int = #line) async throws {
    try await waitOffPool(
      for: entered, awaiting: "a call of hold() on this Latch", file: file, line: line)
  }

  public func release() { released.signal() }

  /// For a call that has ended: a wait of `Holds` for it to hold this latch then ends.
  fileprivate func callEnded() { entered.signal() }

  fileprivate var wasHeld: Bool { isHeld.withLock { $0 } }

  /// Waits for each of `latches` to be held, then releases them all, on one thread of its own: from the first hold to the
  /// release nothing waits for a turn on the tests' threads, however many latches there are. Released where one is never held
  /// too, so that the others do not keep their threads.
  public static func releaseOnceAllAreHeld(
    _ latches: [Latch], file: String = #fileID, line: Int = #line
  ) async throws {
    try await onAThreadOfItsOwn {
      defer { for latch in latches { latch.release() } }
      for latch in latches {
        try waitFor(
          latch.entered, awaiting: "a call of hold() on each of these Latches", file: file,
          line: line)
      }
    }
  }
}

/// Thrown by a wait whose time ran out before what it waited for. Carries its own file and line: a
/// test's thrown error is reported with no line of its own.
public struct NeverHappened: Error, CustomStringConvertible {
  public let event: String
  public let waited: DispatchTimeInterval
  public let file: String
  public let line: Int
  public init(
    _ event: String, waited: DispatchTimeInterval = patience, file: String = #fileID,
    line: Int = #line
  ) {
    self.event = event
    self.waited = waited
    self.file = file
    self.line = line
  }
  public var description: String {
    "the wait at \(file):\(line) waited \(waited) for \(event), which did not happen: the fix cannot be known from here; "
      + "look at the code that should make it happen, whether it ran, threw or is itself blocked"
  }
}

/// Thrown when a helper of this file cannot give what it is for. `description` is the whole of what it says.
public struct TestSupportFailure: Error, CustomStringConvertible {
  public let description: String
  public init(_ description: String) { self.description = description }
}

/// The standard error that the program of an exit test wrote, as text. `status` is its `exitStatus`. Throws where no byte of it
/// came, which the words that the test looks for would tell as a fault of what the program says.
public func standardError(
  _ bytes: [UInt8], endedBy status: some Any, file: String = #fileID, line: Int = #line
) throws -> String {
  guard bytes.isEmpty else { return String(decoding: bytes, as: UTF8.self) }
  let probed = unsafe open("/dev/null", O_RDONLY | O_CLOEXEC)
  let lowestFree = probed >= 0 ? LowestFreeDescriptor.number(probed) : .unknown(errno: errno)
  if probed >= 0 { close(probed) }
  #if os(macOS)
    let isMacOS = true
  #else
    let isMacOS = false
  #endif
  throw TestSupportFailure(
    "standardError(_:endedBy:), called at \(file):\(line): the program of the exit test ended by \(status), and no byte of its standard error came, wanted its words. "
      + whyNoStandardErrorCame(onMacOS: isMacOS, lowestFree: lowestFree, status: "\(status)"))
}

/// The lowest number that the system gives the next file that this process opens.
public enum LowestFreeDescriptor: Sendable {
  case number(Int32)
  /// `open` was refused by this errno.
  case unknown(errno: Int32)
}

/// The cause and the fix, where they can be known from the system and the number, and what to look at where they cannot. `status` is that of the
/// program.
public func whyNoStandardErrorCame(
  onMacOS: Bool, lowestFree: LowestFreeDescriptor, status: String
) -> String {
  let bound =
    "On macOS an exit test gets none where Swift Testing's pipe for it has a number from 10,240 on"
  if onMacOS, case .number(let number) = lowestFree, number >= 10_240 {
    return
      "\(bound), and the lowest free descriptor of this process is now \(number). Run the tests by one-gate test, which bounds how many run at once"
  }
  let seen =
    switch lowestFree {
    case _ where !onMacOS: ""
    case .number(let number):
      " \(bound): the lowest free descriptor of this process is now \(number), so that is not seen to be the cause, though it may have fallen since the program was started."
    case .unknown(let code):
      " \(bound): the lowest free descriptor of this process is not known, as open(\"/dev/null\") failed with errno \(code), \(unsafe String(cString: strerror(code)))."
    }
  return
    "The fix cannot be known from here: look at what the body of the exit test has the program write before it ends by \(status), and whether its standard error went elsewhere, as after a dup2 onto it or a close of it.\(seen)"
}

public func until(
  _ happened: () throws -> Bool, awaiting event: String, file: String = #fileID, line: Int = #line
) async throws {
  let deadline = DispatchTime.now() + patience
  while try !happened() {
    if DispatchTime.now() > deadline { throw NeverHappened(event, file: file, line: line) }
    await Task.yield()
  }
}

public func until(
  _ happened: () -> Bool, after step: () async throws -> Void,
  awaiting event: String, file: String = #fileID, line: Int = #line
) async throws {
  let deadline = DispatchTime.now() + patience
  while true {
    try await step()
    if happened() { return }
    if DispatchTime.now() > deadline { throw NeverHappened(event, file: file, line: line) }
    await Task.yield()
  }
}

extension SQLiteDatabase {
  /// `close()` in a test in which no look has found a file of the database lost, or that has each back and has had the loss forgotten by
  /// `forgetLossMetOnAPersonsWord(_:)`. Any other uses `closeGivingUpLostFiles()`.
  public func closeWithEveryFileThere(file: String = #fileID, line: Int = #line) async throws {
    let met = await close()
    guard met == .closed else {
      throw TestSupportFailure(
        "db.closeWithEveryFileThere() at \(file):\(line) met \(met), wanted .closed: where the test has lost a file of the database, call db.closeGivingUpLostFiles() there, or put the file back and call db.forgetLossMetOnAPersonsWord(_:) with db.lossMet first; else look for what took the file"
      )
    }
  }

  /// `close()` in a test in which a call has met a damaged file: it closes nothing, and the test ends the database by
  /// `closeGivingUpLostFiles()`.
  public func closeThatAFileFoundDamagedHoldsUp(
    file: String = #fileID, line: Int = #line
  ) async throws {
    let met = await close()
    guard case .stillOpenAsAFileIsDamaged = met else {
      throw TestSupportFailure(
        "db.closeThatAFileFoundDamagedHoldsUp() at \(file):\(line) had \(met) from db.close(), wanted .stillOpenAsAFileIsDamaged, as a call on that database has met a damaged file: look at whether SQLite told the database of the damage, by the watch that Connection.tellOfDamage(to:) begins, and at what of it DamageMet.note(_:) takes for damage"
      )
    }
  }
}

public func untilCloseBegan(
  refusing call: () async throws -> Void, file: String = #fileID, line: Int = #line
) async throws {
  let refusals = Counter()
  try await until(
    { refusals.now > 0 },
    after: {
      do { try await call() } catch SQLiteError.closed { refusals.add() }
    },
    awaiting:
      "the call given to untilCloseBegan to throw SQLiteError.closed, as it does once close() began",
    file: file, line: line)
}

public func waitOffPool(
  for semaphore: DispatchSemaphore, awaiting event: String,
  file: String = #fileID, line: Int = #line
) async throws {
  try await onAThreadOfItsOwn { try waitFor(semaphore, awaiting: event, file: file, line: line) }
}

/// What `work` gives, run on a thread made for it: for work that holds its thread until something else happens. The tests
/// have one thread for each core among them all, on Linux the same that DispatchQueue.global() gives, and one held is
/// missing to every other test meanwhile.
public func onAThreadOfItsOwn<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws
  -> T
{
  try await withCheckedThrowingContinuation { continuation in
    Thread { continuation.resume(with: Result { try work() }) }.start()
  }
}

/// Runs the tasks started on it one at a time, each to its first wait, in the order started: without it no test could
/// say which of two tasks called first.
public final class CallOrder: TaskExecutor {
  private let queue = DispatchQueue(label: "calls in order")
  public init() {}

  public func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    queue.async { unsafe job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }

  public func allCalled() async {
    await Task(executorPreference: self) {}.value
  }
}

/// How a read that was given a limit ended, and that limit.
public struct LimitedRead<T: Sendable>: Sendable {
  public let limit: Duration
  public let result: Result<T, any Error>
}

/// Calls `db.read(within:)` with a body that has to come to a point before its limit is over: there it calls `reached`, and what
/// the limit does after that is the test's to see. Where the limit had passed before, as where the system gave the thread of the
/// read no turn for so long, the read has shown nothing: it is made again, each time with twice the limit, until `patience` is
/// over. One that is told so before its limit has passed is given back as it ended. A read that has not ended by `patience` is one
/// that its limit does not stop.
public func limitedRead<T: Sendable>(
  of db: SQLiteDatabase, file: String = #fileID, line: Int = #line,
  _ body:
    @escaping @Sendable (SQLiteReadTx, _ limit: Duration, _ reached: () -> Void) throws -> T
) async throws -> LimitedRead<T> {
  let deadline = DispatchTime.now() + patience
  var next = Duration.seconds(1)
  while true {
    let limit = next
    let (reached, ended) = (Counter(), DispatchSemaphore(value: 0))
    let began = ContinuousClock.now
    let read = Task {
      defer { ended.signal() }
      return try await db.read(within: limit) { tx in try body(tx, limit, reached.add) }
    }
    try await waitOffPool(
      for: ended, awaiting: "the end of a db.read(within: \(limit))", file: file, line: line)
    let result = await read.result
    guard case .failure(SQLiteError.timedOut) = result, reached.now == 0,
      ContinuousClock.now - began >= limit
    else {
      return LimitedRead(limit: limit, result: result)
    }
    if DispatchTime.now() > deadline {
      throw NeverHappened(
        "the body of a db.read(within:) to come to where it calls reached() before its limit, the last of \(limit)",
        file: file, line: line)
    }
    next = limit * 2
  }
}

public final class Events: Sendable {
  private let all = Mutex<[String]>([])
  public init() {}
  public func add(_ event: String) { all.withLock { $0.append(event) } }
  public var list: [String] { all.withLock { $0 } }
}

public final class Counter: Sendable {
  private let value = Mutex(0)
  public init() {}
  public func add() { value.withLock { $0 += 1 } }
  public var now: Int { value.withLock { $0 } }
}

/// The paths of the files this process holds open. Throws where they cannot be listed, as an empty list would say that
/// none is open.
public func openPaths(file: String = #fileID, line: Int = #line) throws -> [String] {
  #if canImport(Darwin)
    return (0..<getdtablesize()).compactMap { descriptor in
      var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
      guard unsafe fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
      return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
  #else
    let folder = "/proc/self/fd/"
    let descriptors: [String]
    do {
      descriptors = try FileManager.default.contentsOfDirectory(atPath: folder)
    } catch {
      throw TestSupportFailure(
        "openPaths(), called at \(file):\(line), could not list \(folder): \(error); wanted one entry there for each file this process holds open: "
          + "the fix cannot be known from here; look whether /proc is mounted where the tests run, and how many files this process holds open"
      )
    }
    return descriptors.compactMap {
      // nil: a descriptor closed since the listing
      try? FileManager.default.destinationOfSymbolicLink(atPath: folder + $0)
    }
  #endif
}

public let textToForget = "a-text-to-forget-" + String(repeating: "q", count: 40)

public func family(_ folder: URL) async throws -> SQLiteDatabase {
  let db = try await freshDatabase(folder)
  try await db.write { tx in
    try tx.execute("CREATE TABLE \"parents\" (\"id\" INTEGER PRIMARY KEY) STRICT")
    try tx.execute(
      "CREATE TABLE \"children\" (\"id\" INTEGER PRIMARY KEY, \"parent\" INTEGER NOT NULL REFERENCES \"parents\"(\"id\") ON DELETE CASCADE) STRICT"
    )
    try tx.execute("INSERT INTO \"parents\" (\"id\") VALUES (1)")
    try tx.execute("INSERT INTO \"children\" (\"id\", \"parent\") VALUES (10, 1)")
  }
  return db
}

public func rebuildParents(_ tx: SQLiteWriteTx, copying: Bool) throws {
  try tx.execute(
    "CREATE TABLE \"parents_new\" (\"id\" INTEGER PRIMARY KEY, \"name\" TEXT) STRICT")
  if copying {
    try tx.execute("INSERT INTO \"parents_new\" (\"id\") SELECT \"id\" FROM \"parents\"")
  }
  try tx.execute("DROP TABLE \"parents\"")
  try tx.execute("ALTER TABLE \"parents_new\" RENAME TO \"parents\"")
}

public func childIDs(in db: SQLiteDatabase) async throws -> [Int64] {
  try await db.read { tx in
    try tx.rows("SELECT \"id\" FROM \"children\" ORDER BY \"id\"").map { try $0["id"] }
  }
}

public struct GoldenDate: Sendable {
  public let date: Date
  public let text: String
  public let readBack: UInt64
}

public func goldenDates() throws -> [GoldenDate] {
  let file = "Tests/TestSupport/Goldens/grdb-dates.tsv"
  let restore =
    "restore it with git checkout HEAD -- \(file), or from the commit that last held it whole (git log -- \(file)), then run swift build --build-tests"
  guard let url = Bundle.module.url(forResource: "Goldens/grdb-dates", withExtension: "tsv") else {
    throw TestSupportFailure(
      "goldenDates() found no Goldens/grdb-dates.tsv in \(Bundle.module.bundlePath), wanted the copy the build makes of \(file): "
        + restore)
  }
  return try String(contentsOf: url, encoding: .utf8).split(
    separator: "\n", omittingEmptySubsequences: false
  ).enumerated().filter { !$0.element.isEmpty }.map { index, line in
    let fields = line.split(separator: "\t").map(String.init)
    guard fields.count == 3, let bits = UInt64(fields[0], radix: 16),
      let back = UInt64(fields[2], radix: 16)
    else {
      throw TestSupportFailure(
        "\(file):\(index + 1): found \"\(line)\", wanted three fields parted by tabs: a date's seconds since 2001 as the hexadecimal bits of a Double, "
          + "the text stored for it, and the bits of the date read back from that text: \(restore)")
    }
    return GoldenDate(
      date: Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits)), text: fields[1],
      readBack: back)
  }
}

/// The path of what is there, with no link in it, as SQLite names the files of a database in that folder.
public func realPath(_ there: URL, file: String = #fileID, line: Int = #line) throws -> String {
  guard let real = unsafe realpath(there.path, nil) else {
    let code = errno
    throw TestSupportFailure(
      "realPath(\(there.path)), called at \(file):\(line), gave no path: realpath() failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted that of a file or a folder that is there: "
        + "make it before this call, or give realPath its folder where the file does not exist yet"
    )
  }
  defer { unsafe free(real) }
  return unsafe String(cString: real)
}

/// Where the log of a database whose file is at `path` stands or would stand, as SQLite names it.
public func logPath(
  besideFileAt path: String, file: String = #fileID, line: Int = #line
) throws -> String {
  try realPath(URL(filePath: path), file: file, line: line) + "-wal"
}

/// The latches and tasks of one test, which are let go and awaited on each way out of `withHolds`.
public final class Holds: Sendable {
  private struct Started: Sendable {
    let cancel: @Sendable () -> Void
    let end: @Sendable () async -> Void
  }

  private let latches = Mutex<[Latch]>([])
  private let tasks = Mutex<[Started]>([])

  fileprivate init() {}

  /// A latch that is released on each way out. The test may release it before.
  public func latch() -> Latch {
    let latch = Latch(ofHolds: ())
    latches.withLock { $0.append(latch) }
    return latch
  }

  /// A task that is awaited on each way out, and cancelled first where the body of `withHolds` threw: what it gives or
  /// throws is the test's to look at.
  @discardableResult
  public func task<T: Sendable>(
    executorPreference: (any TaskExecutor)? = nil,
    _ operation: @escaping @Sendable () async throws -> T
  ) -> Task<T, any Error> {
    keep(Task(executorPreference: executorPreference, operation: operation))
  }

  /// As `task`, for a task that something else began, as the one that `callWaitingForALock` gives.
  @discardableResult
  public func keep<T: Sendable, Failure>(_ task: Task<T, Failure>) -> Task<T, Failure> {
    tasks.withLock {
      $0.append(Started(cancel: { task.cancel() }, end: { _ = await task.result }))
    }
    return task
  }

  /// The connection of `db` that writes, held in a body that writes nothing, by the call that rescues rows: so it ends without an error
  /// whatever became of the files meanwhile. Returns once it is.
  public func theWriter(of db: SQLiteDatabase, file: String = #fileID, line: Int = #line)
    async throws -> HeldCalls
  {
    let latch = latch()
    let held = HeldCalls(
      latches: [latch],
      calls: [
        call(holdingAt: latch) {
          try await db.readToRescueRowsByTheWriter { _ in try latch.hold(file: file, line: line) }
        }
      ])
    try await Self.untilHeld(held, file: file, line: line)
    return held
  }

  /// A write of `db` that has done `first` and is held in its body. Returns once it is.
  public func write(
    of db: SQLiteDatabase,
    after first: @escaping @Sendable (SQLiteWriteTx) throws -> Void = { _ in },
    file: String = #fileID, line: Int = #line
  ) async throws -> HeldCalls {
    let latch = latch()
    let write = call(holdingAt: latch) {
      try await db.write { tx in
        try first(tx)
        try latch.hold(file: file, line: line)
      }
    }
    let held = HeldCalls(latches: [latch], calls: [write])
    try await Self.untilHeld(held, file: file, line: line)
    return held
  }

  /// `count` reads of `db`, each of which has done `first` and is held in its body, and so on a reader of its own. Returns
  /// once all are. By the call that rescues rows, so that they hold their readers whatever becomes of the files, and end without an error.
  public func reads(
    _ count: Int, of db: SQLiteDatabase,
    eachAfter first: @escaping @Sendable (SQLiteReadTx) throws -> Void = { _ in },
    file: String = #fileID, line: Int = #line
  ) async throws -> HeldCalls {
    let latches = (0..<count).map { _ in latch() }
    let reads = latches.map { latch in
      call(holdingAt: latch) {
        try await db.readToRescueRows { tx in
          try first(tx)
          try latch.hold(file: file, line: line)
        }
      }
    }
    let held = HeldCalls(latches: latches, calls: reads)
    try await Self.untilHeld(held, file: file, line: line)
    return held
  }

  fileprivate func call<T: Sendable>(
    holdingAt latch: Latch, _ call: @escaping @Sendable () async throws -> T
  ) -> Task<T, any Error> {
    task {
      defer { latch.callEnded() }
      return try await call()
    }
  }

  /// Returns once each of the calls holds its latch. Where one ended without that, its error is thrown.
  private static func untilHeld(_ held: HeldCalls, file: String, line: Int) async throws {
    try await untilHeld(held.latches, held.calls, file: file, line: line)
  }

  fileprivate static func untilHeld<T: Sendable>(
    _ latches: [Latch], _ calls: [Task<T, any Error>], file: String, line: Int
  ) async throws {
    for (latch, call) in zip(latches, calls) {
      do {
        try await latch.waitEntered(file: file, line: line)
      } catch {
        // a call that threw says why another never came to be held: each is let go and ended first
        for latch in latches { latch.release() }
        for call in calls { call.cancel() }
        for call in calls {
          if case .failure(let thrown) = await call.result, !(thrown is CancellationError) {
            throw thrown
          }
        }
        throw error
      }
      if latch.wasHeld { continue }
      _ = try await call.value
      throw TestSupportFailure(
        "a call that was to hold a Latch, waited for at \(file):\(line), returned without that, wanted it held: have the body of the call reach hold()"
      )
    }
  }

  fileprivate func letGo(cancelling: Bool) async {
    let started = tasks.withLock { $0 }
    if cancelling { for task in started { task.cancel() } }
    for latch in latches.withLock({ $0 }) { latch.release() }
    for task in started { await task.end() }
  }
}

/// Calls of a database that are held in their bodies, as `Holds` made them.
public struct HeldCalls: Sendable {
  fileprivate let latches: [Latch]
  fileprivate let calls: [Task<Void, any Error>]

  /// Lets the calls go on.
  public func release() { for latch in latches { latch.release() } }

  /// Lets the calls go on and waits for their ends, and throws what one of them threw.
  public func end() async throws {
    release()
    for call in calls { try await call.value }
  }
}

/// Runs `body` with latches and tasks of its own. Whichever way it ends, each latch is released and each task has ended before
/// this returns or throws, so that no thread stays held and a caller may delete the folder.
public func withHolds<T>(_ body: (Holds) async throws -> T) async throws -> T {
  let holds = Holds()
  do {
    let value = try await body(holds)
    await holds.letGo(cancelling: false)
    return value
  } catch {
    await holds.letGo(cancelling: true)
    throw error
  }
}

/// What `body` gives on each reader of `db`, with a number of its own from 1 on: each is held until all have a read. By the call that rescues
/// rows, so that each says what it has after a loss or damage too.
public func onEveryReader<T: Sendable>(
  of db: SQLiteDatabase, file: String = #fileID, line: Int = #line,
  _ body: @escaping @Sendable (SQLiteReadTx, _ reader: Int) throws -> T
) async throws -> [T] {
  try await withHolds { holds in
    let latches = (0..<db.readerCount).map { _ in holds.latch() }
    let reads = latches.enumerated().map { n, latch in
      holds.call(holdingAt: latch) {
        try await db.readToRescueRows { tx in
          try latch.hold(file: file, line: line)
          return try body(tx, n + 1)
        }
      }
    }
    try await Holds.untilHeld(latches, reads, file: file, line: line)
    for latch in latches { latch.release() }
    var values: [T] = []
    for read in reads { values.append(try await read.value) }
    return values
  }
}

/// Runs `body` while `count` readers of `db` are held, each by a read of its own that has done `first`, and lets them go as
/// `withHolds` does. An error of `body` goes before one of theirs.
public func withReadersHeld<T>(
  _ count: Int, of db: SQLiteDatabase,
  eachAfter first: @escaping @Sendable (SQLiteReadTx) throws -> Void = { _ in },
  file: String = #fileID, line: Int = #line, _ body: () async throws -> T
) async throws -> T {
  try await withHolds { holds in
    let reads = try await holds.reads(count, of: db, eachAfter: first, file: file, line: line)
    let value = try await body()
    try await reads.end()
    return value
  }
}
