import Foundation
import OneSQLite

// ends this process by SIGALRM after 600 seconds, should the test that started it not kill it: BoundTests holds that no test lasts so long
alarm(600)
func end(_ status: Int32, saying words: String) -> Never {
  FileHandle.standardError.write(Data("OneSQLiteColumnChainChild \(words)\n".utf8))
  exit(status)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
  end(
    2,
    saying:
      "got \(arguments.count - 1) arguments, wanted one, the path of a database file to make where none is: run OneSQLiteColumnChainChild <path>"
  )
}

// SQLite's check-in a920708e936e798a: a table of a chain of generated columns, each the one before within 100 nested abs().
// SQLite reads the new table within CREATE TABLE itself, to find loops among generated columns, and the read of the last column
// codes them all. Where sqlite3.c has not that change, coding recurses once per level of every column's expression, and this
// process ends by a fault of its stack, as no limit of SQLite's counts those levels; with it, the chain is refused as nested
// too deep, by the limit of the depth of expressions, at the tenth column.
let columns = 200
let nesting = 100
let columnDefinitions: [String] = (1...columns).map { i in
  var expression = i == 1 ? "c0" : "g\(i - 1)"
  for _ in 1...nesting { expression = "abs(\(expression))" }
  return "g\(i) AS (\(expression))"
}

do {
  let db = try SQLiteDatabase(path: arguments[1], file: .mustBeNew)
  do {
    try await db.write { tx in
      try tx.execute(
        SQL(trusted: "CREATE TABLE t(c0 INT, \(columnDefinitions.joined(separator: ", ")))"))
      try tx.execute("INSERT INTO t(c0) VALUES (-7)")
    }
    let read: Int? = try await db.read { tx in try tx.value("SELECT g\(columns) FROM t") }
    end(
      3,
      saying: "SELECT g\(columns) FROM t gave \(read.map { "\($0)" } ?? "NULL"), wanted a refusal")
  } catch {
    let said = "\(error)"
    guard said.contains("generated columns nested too deep") else { end(3, saying: said) }
    // the refusal, in the words the package gives SQLite's
    print(said)
  }
  _ = await db.close()
} catch {
  end(3, saying: "\(error)")
}
