import Foundation
import OneSQLite

// Lets a database go whose log it has deleted, with no close, for LetGoWithLostFilesTests. Ends by SIGALRM after 600 seconds, should the
// test that started it not kill it: BoundTests holds that no test lasts so long
alarm(600)
func end(_ status: Int32, saying words: String) -> Never {
  FileHandle.standardError.write(Data("\(words)\n".utf8))
  exit(status)
}
guard CommandLine.arguments.count == 2 else {
  end(
    2,
    saying:
      "OneSQLiteLetGoChild got \(CommandLine.arguments.count - 1) arguments, wanted one, the path of a database file to make where none is: run OneSQLiteLetGoChild <path>"
  )
}
func loseTheLogOfADatabase(at path: String) async throws {
  let db = try SQLiteDatabase(path: path, file: .mustBeNew)
  try await db.write { tx in try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER NOT NULL) STRICT") }
  try FileManager.default.removeItem(atPath: path + "-wal")
}
do { try await loseTheLogOfADatabase(at: CommandLine.arguments[1]) } catch {
  end(3, saying: "\(error)")
}
while true { pause() }
