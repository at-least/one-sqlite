import Dispatch
import Foundation
import OneSQLite
import TestSupport

/// What OneSQLiteMemoryChild tells of one read, which it makes in a process of its own: no other test's memory counts there.
struct MeasuredRead {
  /// The bytes of the rows, or the files that hold the text it looked for.
  let count: Int
  /// By how much the read raised the most memory that the process had had until then.
  let kilobytesGrown: Int

  init(_ call: String, of path: String) async throws {
    let child = try Child(
      try productsFolder().appending(path: "OneSQLiteMemoryChild").path, arguments: [call, path],
      joiningErrors: true)
    let ended = try await onAThreadOfItsOwn {
      try child.toItsEnd(
        within: patienceForLongWork, awaiting: "the end of OneSQLiteMemoryChild \(call)")
    }
    let words = ended.printed.split(whereSeparator: \.isWhitespace)
    let said = words.compactMap { Int($0) }
    guard ended.status == 0, words.count == 2, said.count == 2 else {
      throw TestSupportFailure(
        "OneSQLiteMemoryChild \(call) \(path) ended with \(ended.status) and printed \(ended.printed.debugDescription), wanted 0 and two numbers alone, what it read and the kilobytes that its memory grew by: "
          + "mend what it printed beside them, or the call that it was given")
    }
    (count, kilobytesGrown) = (said[0], said[1])
  }
}
