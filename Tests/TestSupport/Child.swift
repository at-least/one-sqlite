public import Dispatch
import Foundation
import Synchronization

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A program that a test starts: the one way to start one beside tests that have databases open.
///
/// Not Foundation's Process: on Linux it reads the list of this process's open files before it starts a program, and past
/// some 1,300 of them reads beyond the end of its buffer, which at times ends the whole run of the tests with signal 11.
/// The tests run side by side, and each database holds several files open.
///
/// It is started with a core limit of 0, whatever the machine gives: one that ends by a trap, as a Swift program does by an error
/// that nothing caught, would leave a core file in the folder it runs in, which is the checkout, and the gate records no pass
/// for a checkout that changed under it. This process has that limit too from the first start of one on. The program may raise
/// it again, as far as the machine lets it.
public final class Child: Sendable {
  private let executable: String
  private let pid: Int32
  private let output: Int32
  /// `isEnded`: whether `kill()` or `toItsEnd(within:awaiting:)` was called, or a `nextLine` gave up, each of which gives
  /// `pid` and `output` free.
  /// `readers`: the threads that read `output`. It is closed by the last of them once the program is ended, or by `kill()`
  /// where none reads, so that no thread reads a descriptor that was closed, which may be another file's by then.
  private let state = Mutex((isEnded: false, readers: 0))

  /// One child starts at a time, so that none is started between the making of another's pipe and its close-on-exec flags.
  /// What it holds is a low descriptor, taken at the first start and kept: a program is given its output by that number, as macOS
  /// refuses one from 10,240 (OPEN_MAX) on in the actions of posix_spawn, and the databases of the tests that run side by side have
  /// about that many files open. The program then wrote to this process's own output, and the test read none.
  private static let starting = Mutex<Int32?>(nil)

  /// `joiningErrors`: what the program writes to its standard error comes in its output, in the order written; else it
  /// goes where this process's own goes. `raisingTheCoreLimitBefore`: for the test that the program has a core limit of 0 whatever
  /// this process had. The limit is one for all tests of the process, so it is raised here, while no other `Child` starts, and
  /// never by a test itself: another's program could be given it, or another's start lower it before it was seen.
  public init(
    _ executable: String, arguments: [String], joiningErrors: Bool = false,
    raisingTheCoreLimitBefore: Bool = false
  ) throws {
    self.executable = executable
    (pid, output) = try Self.starting.withLock { low in
      let given: Int32
      if let low {
        given = low
      } else {
        given = try Self.openNothing(for: executable)
        low = given
      }
      if raisingTheCoreLimitBefore { try Self.setTheCoreLimit(asFarAsTheMachineLetsIt: true) }
      return try Self.start(
        executable, arguments: arguments, joiningErrors: joiningErrors, by: given)
    }
  }

  /// A descriptor of /dev/null.
  private static func openNothing(for executable: String) throws -> Int32 {
    let nothing = unsafe open("/dev/null", O_RDONLY | O_CLOEXEC)
    guard nothing >= 0 else {
      let code = errno
      throw TestSupportFailure(
        "Child(_:arguments:joiningErrors:) could not open /dev/null to start \(executable): open() failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted a descriptor: "
          + "look at how many files this test process holds open against ulimit -n"
      )
    }
    return nothing
  }

  private static func start(
    _ executable: String, arguments: [String], joiningErrors: Bool, by low: Int32
  ) throws -> (Int32, Int32) {
    try setTheCoreLimit(asFarAsTheMachineLetsIt: false)
    let nothing = try openNothing(for: executable)
    defer { close(nothing) }
    var pipe: [Int32] = [0, 0]
    guard unsafe Foundation.pipe(&pipe) == 0 else {
      let code = errno
      throw TestSupportFailure(
        "Child(_:arguments:joiningErrors:) got no pipe for the output of \(executable): pipe() failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted two file descriptors: "
          + "the fix cannot be known from here; look at that error, and at how many files this test process holds open against ulimit -n"
      )
    }
    // no child keeps an end of a pipe but its own output: the output would not end while that child ran
    for end in pipe { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
    #if canImport(Darwin)
      var actions: posix_spawn_file_actions_t?
    #else
      var actions = unsafe posix_spawn_file_actions_t()
    #endif
    unsafe posix_spawn_file_actions_init(&actions)
    defer { unsafe posix_spawn_file_actions_destroy(&actions) }
    // the program inherits neither `low` nor the pipe's ends
    let isLow = dup2(pipe[1], low) == low && fcntl(low, F_SETFD, FD_CLOEXEC) == 0
    var refusal = isLow ? 0 : errno
    for number in joiningErrors ? [1, 2] : [Int32(1)] where refusal == 0 {
      refusal = unsafe posix_spawn_file_actions_adddup2(&actions, low, number)
    }
    // no writing end but the program's own stays open, as the output would not end
    defer {
      _ = dup2(nothing, low)
      _ = fcntl(low, F_SETFD, FD_CLOEXEC)
    }
    guard refusal == 0 else {
      close(pipe[0])
      close(pipe[1])
      throw TestSupportFailure(
        "Child(_:arguments:joiningErrors:) could not give \(executable) its output by the descriptor \(low): errno \(refusal), \(unsafe String(cString: strerror(refusal))), wanted 0: "
          + "macOS refuses a descriptor from 10,240 on; look at how many files this test process had open at its first Child"
      )
    }
    // a process group of its own, so that what the program started itself is killed with it, unless that took another group.
    // Allocated, as a variable of the type is unsafe to the compiler on macOS, where it holds a pointer, and not on Linux
    #if canImport(Darwin)
      let attributes = UnsafeMutablePointer<posix_spawnattr_t?>.allocate(capacity: 1)
    #else
      let attributes = UnsafeMutablePointer<posix_spawnattr_t>.allocate(capacity: 1)
    #endif
    defer { unsafe attributes.deallocate() }
    unsafe posix_spawnattr_init(attributes)
    defer { unsafe posix_spawnattr_destroy(attributes) }
    unsafe posix_spawnattr_setflags(
      attributes, Int16(POSIX_SPAWN_SETPGROUP) | Int16(POSIX_SPAWN_SETSIGMASK))
    unsafe posix_spawnattr_setpgroup(attributes, 0)
    // the threads that run the tests block most signals, and the program would have them blocked too: its own alarm would not end it
    var none = sigset_t()
    unsafe sigemptyset(&none)
    unsafe posix_spawnattr_setsigmask(attributes, &none)
    let argv: [UnsafeMutablePointer<CChar>?] =
      unsafe ([executable] + arguments).map { unsafe strdup($0) } + [nil]
    defer { for unsafe arg in unsafe argv { unsafe free(arg) } }
    var pid: pid_t = 0
    let code = unsafe posix_spawn(&pid, executable, &actions, attributes, argv, environ)
    close(pipe[1])
    guard code == 0 else {
      close(pipe[0])
      throw TestSupportFailure(
        "Child(_:arguments:joiningErrors:) could not start \(executable) with \(arguments): posix_spawn gave \(code), \(unsafe String(cString: strerror(code))), wanted 0: "
          + "run swift build --build-tests, which builds the programs the tests start, and look whether that file is there"
      )
    }
    return (pid, pipe[0])
  }

  /// To 0, or as far up as it goes. posix_spawn takes no limit for the program, which has the ones of this process as it starts.
  private static func setTheCoreLimit(asFarAsTheMachineLetsIt isRaised: Bool) throws {
    #if canImport(Glibc)
      let coreLimit = __rlimit_resource_t(RLIMIT_CORE.rawValue)
    #else
      let coreLimit = RLIMIT_CORE
    #endif
    var limit = rlimit()
    let isRead = unsafe getrlimit(coreLimit, &limit) == 0
    limit.rlim_cur = isRaised ? limit.rlim_max : 0
    guard isRead, unsafe setrlimit(coreLimit, &limit) == 0 else {
      let code = errno
      throw TestSupportFailure(
        "Child(_:arguments:joiningErrors:) could not set the core limit to \(limit.rlim_cur): \(isRead ? "setrlimit" : "getrlimit") failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted 0: "
          + "the fix cannot be known from here; look at that error"
      )
    }
  }

  /// The next line the program prints, or nil once its output has ended; a last line without its newline is dropped. Where
  /// neither has come within `patience`, the program is killed with what it started in its process group, and `NeverHappened`
  /// thrown, with what it had printed of the line: that ends the program as `kill` does. Stops the tests where the program
  /// was ended before.
  /// `beforeGivingUp`: for the test of this call alone. It is run once `patience` is over, before the look whether the program was ended
  /// meanwhile.
  public func nextLine(
    within patience: DispatchTimeInterval = TestSupport.patience,
    beforeGivingUp: @escaping @Sendable () throws -> Void = {}, file: String = #fileID,
    line: Int = #line
  ) async throws -> String? {
    startToRead(by: "nextLine()", file: file, line: line)
    return try await withCheckedThrowingContinuation { continuation in
      // its own: it is held until the program prints
      Thread { [self] in
        let read = Result {
          try readLine(within: patience, beforeGivingUp: beforeGivingUp, file: file, line: line)
        }
        endToRead()
        continuation.resume(with: read)
      }.start()
    }
  }

  private func readLine(
    within patience: DispatchTimeInterval, beforeGivingUp: () throws -> Void, file: String,
    line: Int
  ) throws -> String? {
    let deadline = DispatchTime.now() + patience
    var bytes: [UInt8] = []
    var byte: UInt8 = 0
    while true {
      let now = DispatchTime.now()
      // rounded up, as a poll of 0 ms before the deadline would give up too early
      let left =
        now < deadline
        ? min((deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000 + 1, 60_000) : 0
      guard isReadable(within: Int32(left)) else {
        if left > 0 { continue }
        break
      }
      guard withUnsafeMutableBytes(of: &byte, { unsafe readSome(into: $0) }) == 1 else {
        return nil
      }
      if byte == 10 { return String(decoding: bytes, as: UTF8.self) }
      bytes.append(byte)
      // a program that prints on and on without a newline
      if left == 0 { break }
    }
    try beforeGivingUp()
    // else `kill()` was called while the line was awaited, and the pid is another's to use by now
    let isMineToEnd = state.withLock { state in
      defer { state.isEnded = true }
      return !state.isEnded
    }
    if isMineToEnd {
      signalKill()
      _ = try status()
    }
    let printed = String(decoding: bytes, as: UTF8.self)
    throw NeverHappened(
      "a line that \(executable) prints (of it, it had printed \(printed.debugDescription))",
      waited: patience, file: file, line: line)
  }

  /// Whether a read of the output would give something, or its end, within `milliseconds`.
  private func isReadable(within milliseconds: Int32) -> Bool {
    var asked = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
    let answer = unsafe poll(&asked, 1, milliseconds)
    let code = errno
    if answer >= 0 { return answer > 0 }
    // a signal that the process got says nothing of the output
    if code == EINTR { return false }
    fatalError(
      "Child could not wait for what \(executable) prints: poll(\(output)) failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted 0 or 1: "
        + "the fix cannot be known from here; look at that error"
    )
  }

  /// What `read` gives of the output: 0 once it has ended.
  private func readSome(into buffer: UnsafeMutableRawBufferPointer) -> Int {
    while true {
      let answer = unsafe read(output, buffer.baseAddress, buffer.count)
      let code = errno
      if answer >= 0 { return answer }
      // a signal that the process got says nothing of the output
      if code == EINTR { continue }
      fatalError(
        "Child could not read what \(executable) printed: read(\(output)) failed with errno \(code), \(unsafe String(cString: strerror(code))), wanted the output of the program: "
          + "the fix cannot be known from here; look for what in this process closes descriptors that are not its own"
      )
    }
  }

  /// Kills the program and what it started in its process group, waits for its end and closes its output. Returns the signal
  /// that ended it: SIGKILL, another where one had ended it before this call, or 0 where it had exited. Stops the tests where
  /// `kill` or `toItsEnd` was called before.
  public func kill(file: String = #fileID, line: Int = #line) throws -> Int32 {
    let isUnread = state.withLock { state in
      stopWhereEnded(state.isEnded, by: "kill()", file: file, line: line)
      state.isEnded = true
      return state.readers == 0
    }
    // else the thread that reads closes it, once the program's end has ended the output
    defer { if isUnread { close(output) } }
    signalKill()
    return try status() & 0x7f
  }

  private func startToRead(by call: String, file: String, line: Int) {
    state.withLock { state in
      stopWhereEnded(state.isEnded, by: call, file: file, line: line)
      state.readers += 1
    }
  }

  private func endToRead() {
    let isLast = state.withLock { state in
      state.readers -= 1
      return state.isEnded && state.readers == 0
    }
    if isLast { close(output) }
  }

  private func stopWhereEnded(_ isEnded: Bool, by call: String, file: String, line: Int) {
    guard !isEnded else {
      fatalError(
        "Child's \(call), called at \(file):\(line), found \(executable) ended by an earlier kill() or toItsEnd(within:awaiting:), or by a nextLine() that threw NeverHappened, wanted no call after the one that ends it: "
          + "its pid and its descriptor may be another program's and another test's by now; delete this call, or the earlier one"
      )
    }
  }

  /// To the program itself too: it may have left the group it was started in.
  private func signalKill() {
    _ = Foundation.kill(-pid, SIGKILL)
    _ = Foundation.kill(pid, SIGKILL)
  }

  /// Returns once the program has ended, and leaves its pid the program's until `status()`, so that a kill meanwhile can meet no
  /// other one; or once the system says that it cannot tell, whose error `status()` then throws.
  private func waitForTheEnd() {
    // allocated, as a variable of the type is unsafe to the compiler on macOS, where it holds a pointer, and not on Linux
    let told = UnsafeMutablePointer<siginfo_t>.allocate(capacity: 1)
    defer { unsafe told.deallocate() }
    while true {
      let answer = unsafe waitid(P_PID, id_t(pid), told, WEXITED | WNOWAIT)
      let code = errno
      if answer == -1, code == EINTR { continue }
      guard answer == 0, unsafe told.pointee.si_code == Int32(CLD_STOPPED) else { return }
      // macOS answers for a program that has stopped too, which WEXITED does not ask for, and again at once until that stop is
      // taken. This takes it, and nothing of a program that has ended since
      _ = unsafe waitid(P_PID, id_t(pid), told, WSTOPPED | WNOHANG)
    }
  }

  /// As waitpid gives it, which waits for the program's end and gives its pid free.
  private func status() throws -> Int32 {
    while true {
      var status: Int32 = 0
      let answer = unsafe waitpid(pid, &status, 0)
      let code = errno
      if answer == pid { return status }
      if answer == -1, code == EINTR { continue }
      throw TestSupportFailure(
        "Child could not learn how \(executable) ended: waitpid(\(pid)) gave \(answer) with errno \(code), \(unsafe String(cString: strerror(code))), wanted \(pid): "
          + "the fix cannot be known from here; look for what else in this process waits for its children, or ignores SIGCHLD"
      )
    }
  }

  public struct Ended: Sendable {
    /// What the program exited with, or the signal that ended it: 0 only where it ended well.
    public let status: Int32
    public let printed: String
  }

  /// Holds its thread until the program has ended, and gives all that it printed. Called in place of `nextLine` and `kill`.
  /// Where the program has not ended within `patience` it is killed with what it started in its process group, and
  /// `NeverHappened` thrown, with what it had printed. Stops the tests where the program was ended before.
  public func toItsEnd(
    within patience: DispatchTimeInterval, awaiting event: String,
    file: String = #fileID, line: Int = #line
  ) throws -> Ended {
    state.withLock { state in
      stopWhereEnded(
        state.isEnded, by: "toItsEnd(within:awaiting:)", file: file, line: line)
      state = (isEnded: true, readers: state.readers + 1)
    }
    let printed = Printed()
    let outputEnded = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    Thread { [self] in
      readToItsEnd(into: printed)
      endToRead()
      outputEnded.signal()
    }.start()
    // a thread of its own, which has ended once `exited` is signalled: the pid is waited for by none after `status()` gave it free
    Thread { [self] in
      waitForTheEnd()
      exited.signal()
    }.start()
    let deadline = DispatchTime.now() + patience
    let isOutputEnded = outputEnded.wait(timeout: deadline) == .success
    guard isOutputEnded, exited.wait(timeout: deadline) == .success else {
      signalKill()
      // Not by the caller's patience, which may be too short for these threads to run
      if exited.wait(timeout: .now() + TestSupport.patience) == .success { _ = try status() }
      // for the last of what it printed; bounded, as a program that it started in another group may hold the output open.
      // Not where the output had ended: that signal is taken, and no other comes
      if !isOutputEnded { _ = outputEnded.wait(timeout: .now() + TestSupport.patience) }
      throw NeverHappened(
        "\(event) (it had printed \(printed.text.debugDescription))", waited: patience, file: file,
        line: line)
    }
    let status = try status()
    let signal = status & 0x7f
    return Ended(
      status: signal == 0 ? status >> 8 & 0xff : signal,
      printed: printed.text)
  }

  private final class Printed: Sendable {
    let bytes = Mutex<[UInt8]>([])
    var text: String { String(decoding: bytes.withLock { $0 }, as: UTF8.self) }
  }

  private func readToItsEnd(into printed: Printed) {
    var some = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = some.withUnsafeMutableBytes { unsafe readSome(into: $0) }
      guard count > 0 else { return }
      printed.bytes.withLock { $0 += some.prefix(count) }
    }
  }
}
