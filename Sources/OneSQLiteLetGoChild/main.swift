import Foundation
import OneSQLite

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// Lets a database go whose log it has deleted, with no close or after one that told it, for LetGoWithLostFilesTests. Ends by SIGALRM after 600 seconds, should the
// test that started it not kill it: BoundTests holds that no test lasts so long
alarm(600)
/// The standard error that it was started with, also once nobody reads the one that the database writes to.
let errors = FileHandle(fileDescriptor: dup(STDERR_FILENO), closeOnDealloc: false)
func end(_ status: Int32, saying words: String) -> Never {
  errors.write(Data("OneSQLiteLetGoChild \(words)\n".utf8))
  exit(status)
}
let nobodyReads = "--nobody-reads-its-errors"
/// What its standard error is once nobody reads it.
enum LostErrors: String, CaseIterable {
  case pipe
  case socket
  #if canImport(Darwin)
    /// The program itself has set F_SETNOSIGPIPE on it, which Linux has not.
    case pipeWithoutSIGPIPE = "pipe-without-sigpipe"
  #endif
}
let itsCloseToldTheLoss = "--its-close-told-the-loss"
/// What is lost of the database between the close that told of its log and the moment in which it is let go.
enum LostSince: String, CaseIterable {
  case nothing
  case file
}
let words = CommandLine.arguments.dropFirst()
/// Nil where somebody reads its standard error to its end.
let lostErrors =
  words.count == 3 && words[2] == nobodyReads ? LostErrors(rawValue: words[3]) : nil
/// Nil where it calls no close.
let lostSince =
  words.count == 3 && words[2] == itsCloseToldTheLoss ? LostSince(rawValue: words[3]) : nil
guard words.count == 1 || lostErrors != nil || lostSince != nil else {
  end(
    2,
    saying:
      "got the arguments \(words), wanted the path of a database file to make where none is, and after it nothing, or \(nobodyReads) and one of \(LostErrors.allCases.map(\.rawValue)), or \(itsCloseToldTheLoss) and one of \(LostSince.allCases.map(\.rawValue)): run OneSQLiteLetGoChild <path>"
  )
}

/// SIGPIPE ends the program, whatever it was started with. The threads of a database take the mask over as it is opened.
func dieBySIGPIPE() {
  var signals = sigset_t()
  guard unsafe sigemptyset(&signals) == 0, unsafe sigaddset(&signals, SIGPIPE) == 0,
    unsafe pthread_sigmask(SIG_UNBLOCK, &signals, nil) == 0
  else { end(4, saying: "could not have SIGPIPE end it: errno \(errno)") }
  _ = signal(SIGPIPE, SIG_DFL)
}
/// Its standard error is from here on a pipe or a socket whose other end is closed.
func loseTheReader(of lost: LostErrors) {
  #if canImport(Glibc)
    let stream = Int32(SOCK_STREAM.rawValue)
  #else
    let stream = SOCK_STREAM
  #endif
  var ends: [Int32] = [0, 0]
  let isMade =
    switch lost {
    case .pipe: unsafe pipe(&ends) == 0
    case .socket: unsafe socketpair(AF_UNIX, stream, 0, &ends) == 0
    #if canImport(Darwin)
      case .pipeWithoutSIGPIPE:
        unsafe pipe(&ends) == 0 && fcntl(ends[1], F_SETNOSIGPIPE, 1) == 0
    #endif
    }
  guard isMade, close(ends[0]) == 0, dup2(ends[1], STDERR_FILENO) == STDERR_FILENO
  else { end(4, saying: "could not make a \(lost.rawValue) that nobody reads: errno \(errno)") }
}

#if canImport(Darwin)
  /// The names of the threads of this program, without one that has ended.
  func namesOfTheThreads() throws -> [String] {
    struct Refused: Error { let call: String, code: Int32 }
    let task = task_self_trap()
    defer { mach_port_deallocate(task, task) }
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    let answer = unsafe task_threads(task, &threads, &count)
    guard answer == KERN_SUCCESS, let threads = unsafe threads else {
      throw Refused(call: "task_threads", code: answer)
    }
    let all = unsafe Array(UnsafeBufferPointer(start: threads, count: Int(count)))
    defer {
      for thread in all { mach_port_deallocate(task, thread) }
      vm_deallocate(
        task, vm_address_t(UInt(bitPattern: threads)),
        vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
    }
    return try all.compactMap { thread in
      guard let thread = unsafe pthread_from_mach_thread_np(thread) else { return nil }
      var bytes = [CChar](repeating: 0, count: 64)
      let refusal = unsafe pthread_getname_np(thread, &bytes, bytes.count)
      if refusal == ESRCH { return nil }
      guard refusal == 0 else { throw Refused(call: "pthread_getname_np", code: refusal) }
      return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
  }
#else
  /// The names of the threads of this program, without one that has ended.
  func namesOfTheThreads() throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: "/proc/self/task")
      .compactMap(name(ofTheThread:))
  }
  /// The name of a thread of this program, and nil where it has ended.
  func name(ofTheThread id: String) throws -> String? {
    struct Refused: Error { let call, path: String, errno: Int32 }
    let path = "/proc/self/task/\(id)/comm"
    let comm = unsafe open(path, O_RDONLY | O_CLOEXEC)
    guard comm >= 0 else {
      if errno == ENOENT { return nil }
      throw Refused(call: "open", path: path, errno: errno)
    }
    defer { close(comm) }
    var bytes = [UInt8](repeating: 0, count: 64)
    let count = unsafe read(comm, &bytes, bytes.count)
    guard count >= 0 else {
      if errno == ESRCH { return nil }
      throw Refused(call: "read", path: path, errno: errno)
    }
    return String(decoding: bytes.prefix(count), as: UTF8.self)
  }
#endif

/// The threads of the database, by the name that OneSQLite gives them. Ends the program where the system does not say which it has: it
/// would take that for none.
func threadsOfTheDatabase() -> Int {
  do {
    return try namesOfTheThreads().count { $0.hasPrefix("sqlite") }
  } catch { end(5, saying: "could not learn which threads it has: \(error)") }
}

/// The database is let go as this returns. `act` runs right before that.
func loseTheLogOfADatabase(at path: String, andThen act: () -> Void) async throws {
  let db = try SQLiteDatabase(path: path, file: .mustBeNew)
  try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT") }
  try FileManager.default.removeItem(atPath: path + "-wal")
  if let lostSince {
    let answer = await db.close()
    guard case .stillOpen = answer else {
      end(5, saying: "wanted its close to tell that the log is lost, and got \(answer)")
    }
    if lostSince == .file { try FileManager.default.removeItem(atPath: path) }
  }
  withExtendedLifetime(db, act)
}
if lostErrors != nil { dieBySIGPIPE() }
do {
  try await loseTheLogOfADatabase(at: CommandLine.arguments[1]) {
    guard lostErrors != nil || lostSince != nil else { return }
    guard threadsOfTheDatabase() > 0 else {
      end(
        5,
        saying:
          "found no thread whose name begins with sqlite while the database is open, by which it learns that the line was tried: give threadsOfTheDatabase() the name that OneSQLite gives them now"
      )
    }
    if let lostErrors { loseTheReader(of: lostErrors) }
  }
} catch {
  end(3, saying: "could not make a database and delete its log: \(error)")
}
if lostErrors != nil || lostSince != nil {
  // the thread that writes the line has written it, or tried to, before it ends
  while threadsOfTheDatabase() > 0 { usleep(1000) }
  print("it goes on")
  #if canImport(Darwin)
    if lostErrors != nil {
      print("F_GETNOSIGPIPE of its standard error: \(fcntl(STDERR_FILENO, F_GETNOSIGPIPE))")
    }
  #endif
  exit(0)
}
while true { pause() }
