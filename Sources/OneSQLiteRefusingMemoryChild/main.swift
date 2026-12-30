import CSQLite
import Foundation
import OneSQLite

// ends this process by SIGALRM after 600 seconds, should the test that started it not kill it: BoundTests holds that no test lasts so long
alarm(600)
func end(_ status: Int32, saying words: String) -> Never {
  FileHandle.standardError.write(Data("OneSQLiteRefusingMemoryChild \(words)\n".utf8))
  exit(status)
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
  end(
    2,
    saying:
      "got \(arguments.count - 1) arguments, wanted one, the path of a database file to make where none is: run OneSQLiteRefusingMemoryChild <path>"
  )
}

var methods = unsafe memoryMethods()
let configured = unsafe csqlite_configure_memory(&methods)
guard configured == SQLITE_OK else {
  end(
    2,
    saying:
      "SQLite answered sqlite3_config(SQLITE_CONFIG_MALLOC) with \(configured), wanted SQLITE_OK (0): SQLite was used in this process before this line, or the methods are not whole"
  )
}

// SQLite's check-in 338ac7843fa075d3d: json_each() copies a root path longer than the 100 bytes its cursor keeps within itself
// into an allocation. Where that fails and sqlite3.c has not the change, the failure goes unseen: the "root" column of the row
// reads past the buffer. Package.swift builds SQLite with SQLITE_DEFAULT_MEMSTATUS=0, by which PRAGMA hard_heap_limit refuses
// nothing, so no SQL makes the allocation fail: the allocator above refuses the one of that copy's size, from here on.
let pathLength = 1498
let key = String(repeating: "k", count: pathLength - 2)
// the copy's size: the 100 bytes of room within the cursor, the path and the 10 that jsonStringGrow() adds, and the 9 that
// sqlite3RCStrNew() puts before its text: 1617, a size nothing else in the query asks for
let copySize = Int32(pathLength + 100 + 10 + 9)

do {
  let db = try SQLiteDatabase(path: arguments[1], file: .mustBeNew)
  try await db.write { tx in
    try tx.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, r TEXT)")
    try tx.execute("INSERT INTO t VALUES (1, \(key)), (2, \(key))")
    try tx.execute("UPDATE t SET r = '$.' || r")
  }
  refuseAllocations(ofSize: copySize)
  do {
    let roots: [Bool] = try await db.read { tx in
      try tx.values(
        "SELECT j.root = t.r FROM t, json_each(jsonb('{\"' || \(key) || '\": 1}'), t.r) AS j")
    }
    end(3, saying: "the query gave \(roots), wanted a refusal")
  } catch {
    let said = "\(error)"
    guard said.contains("out of memory") else { end(3, saying: said) }
    // the refusal, in the words the package gives SQLite's
    print(said)
  }
  _ = await db.close()
} catch {
  end(3, saying: "\(error)")
}
