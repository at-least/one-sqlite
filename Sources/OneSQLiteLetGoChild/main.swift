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
func end(_ status: Int32, saying words: String) -> Never {
  FileHandle.standardError.write(Data("\(words)\n".utf8))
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
      "OneSQLiteLetGoChild got the arguments \(CommandLine.arguments.dropFirst()), wanted the path of a database file to make where none is, and after it \(nobodyReads) or nothing: run OneSQLiteLetGoChild <path>"
  )
}
func loseTheLogOfADatabase(at path: String) async throws {
  let db = try SQLiteDatabase(path: path, file: .mustBeNew)
  try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT") }
  try FileManager.default.removeItem(atPath: path + "-wal")
}
/// Its standard error is a pipe from here on whose reading end is closed, and SIGPIPE ends it, whatever it was started with.
func loseTheReaderOfTheErrors() {
  var ends: [Int32] = [0, 0]
  var signals = sigset_t()
  guard unsafe pipe(&ends) == 0, dup2(ends[1], STDERR_FILENO) == STDERR_FILENO,
    close(ends[0]) == 0, close(ends[1]) == 0, unsafe sigemptyset(&signals) == 0,
    unsafe sigaddset(&signals, SIGPIPE) == 0,
    unsafe pthread_sigmask(SIG_UNBLOCK, &signals, nil) == 0
  else {
    end(4, saying: "OneSQLiteLetGoChild could not make a pipe that nobody reads: errno \(errno)")
  }
  _ = signal(SIGPIPE, SIG_DFL)
}
if !hasReader { loseTheReaderOfTheErrors() }
do { try await loseTheLogOfADatabase(at: CommandLine.arguments[1]) } catch {
  end(3, saying: "\(error)")
}
#if os(Linux)
  /// The threads of the database, by the name that OneSQLite gives them.
  func threadsOfTheDatabase() -> Int {
    let threads = "/proc/self/task"
    return ((try? FileManager.default.contentsOfDirectory(atPath: threads)) ?? []).count {
      (try? String(contentsOfFile: "\(threads)/\($0)/comm", encoding: .utf8))?.hasPrefix("sqlite")
        == true
    }
  }
  if !hasReader {
    // the thread that writes the line has written it, or tried to, before it ends
    while threadsOfTheDatabase() > 0 { usleep(1000) }
    print("it goes on")
    exit(0)
  }
#endif
while true { pause() }
