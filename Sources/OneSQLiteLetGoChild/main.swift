import Foundation
import OneSQLite

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// Lets a database go whose log it has deleted, with no close, for LetGoWithLostFilesTests. Ends by SIGALRM after 600 seconds, should the
// test that started it not kill it: BoundTests holds that no test lasts so long
alarm(600)
/// The standard error that it was started with, also once nobody reads the one that the database writes to.
let errors = FileHandle(fileDescriptor: dup(STDERR_FILENO), closeOnDealloc: false)
func end(_ status: Int32, saying words: String) -> Never {
  errors.write(Data("OneSQLiteLetGoChild \(words)\n".utf8))
  exit(status)
}
let nobodyReads = "--nobody-reads-its-errors"
let hasReader = CommandLine.arguments.count == 2
guard
  hasReader || CommandLine.arguments.count == 3 && CommandLine.arguments[2] == nobodyReads
else {
  end(
    2,
    saying:
      "got the arguments \(CommandLine.arguments.dropFirst()), wanted the path of a database file to make where none is, and after it \(nobodyReads) or nothing: run OneSQLiteLetGoChild <path>"
  )
}
#if !os(Linux)
  if !hasReader {
    end(
      2,
      saying:
        "got \(nobodyReads), wanted the path of a database file alone on this system: with it the program ends once the threads of the database have, which it finds in Linux's /proc/self/task alone"
    )
  }
#endif

/// SIGPIPE ends the program, whatever it was started with. The threads of a database take the mask over as it is opened.
func dieBySIGPIPE() {
  var signals = sigset_t()
  guard unsafe sigemptyset(&signals) == 0, unsafe sigaddset(&signals, SIGPIPE) == 0,
    unsafe pthread_sigmask(SIG_UNBLOCK, &signals, nil) == 0
  else { end(4, saying: "could not have SIGPIPE end it: errno \(errno)") }
  _ = signal(SIGPIPE, SIG_DFL)
}
/// Its standard error is a pipe from here on whose reading end is closed.
func loseTheReaderOfTheErrors() {
  var ends: [Int32] = [0, 0]
  guard unsafe pipe(&ends) == 0, close(ends[0]) == 0, dup2(ends[1], STDERR_FILENO) == STDERR_FILENO
  else { end(4, saying: "could not make a pipe that nobody reads: errno \(errno)") }
}

#if os(Linux)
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
  /// The threads of the database, by the name that OneSQLite gives them. Ends the program where the system does not say which it has: it
  /// would take that for none.
  func threadsOfTheDatabase() -> Int {
    do {
      return try FileManager.default.contentsOfDirectory(atPath: "/proc/self/task").count {
        try name(ofTheThread: $0)?.hasPrefix("sqlite") == true
      }
    } catch { end(5, saying: "could not learn which threads it has: \(error)") }
  }
#endif

/// The database is let go as this returns. `act` runs right before that.
func loseTheLogOfADatabase(at path: String, andThen act: () -> Void) async throws {
  let db = try SQLiteDatabase(path: path, file: .mustBeNew)
  try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT") }
  try FileManager.default.removeItem(atPath: path + "-wal")
  withExtendedLifetime(db, act)
}
if !hasReader { dieBySIGPIPE() }
do {
  try await loseTheLogOfADatabase(at: CommandLine.arguments[1]) {
    if hasReader { return }
    #if os(Linux)
      guard threadsOfTheDatabase() > 0 else {
        end(
          5,
          saying:
            "found no thread whose name begins with sqlite while the database is open, by which it learns that the line was tried: give threadsOfTheDatabase() the name that OneSQLite gives them now"
        )
      }
    #endif
    loseTheReaderOfTheErrors()
  }
} catch {
  end(3, saying: "could not make a database and delete its log: \(error)")
}
#if os(Linux)
  if !hasReader {
    // the thread that writes the line has written it, or tried to, before it ends
    while threadsOfTheDatabase() > 0 { usleep(1000) }
    print("it goes on")
    exit(0)
  }
#endif
while true { pause() }
