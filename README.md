# OneSQLite

Agents write this project entirely, and it is fully optimized for agent vibe coding and debugging. This README is
the one file written for a human; every other file is written by an agent for agents.

[SQLite](https://sqlite.org) for Swift under a small synchronous API: one file, one writer connection and four readers
in WAL mode, owned by the package and never handed out. It carries its own SQLite and needs nothing from the system.
It runs on macOS 15, iOS 26 and later, and on Linux.

## Use

```swift
.package(url: "https://github.com/at-least/one-sqlite.git", exact: "0.32.0")   // .product(name: "OneSQLite", package: "one-sqlite")
```

```swift
import Foundation
import OneSQLite

let db = try SQLiteDatabase(path: "/srv/db/app.db", file: .mustExist)

try await db.write { tx in
  try tx.execute("UPDATE \"stories\" SET \"name\" = \(name) WHERE \"id\" = \(id)")
}

let made: Int64 = try await db.write { tx in
  try tx.insert("INSERT INTO \"stories\" (\"name\", \"made_at\") VALUES (\(name), \(Date()))")
}

let names: [String] = try await db.read { tx in
  try tx.values("SELECT \"name\" FROM \"stories\" WHERE \"id\" IN (\(ids)) ORDER BY \"id\"")
}

let count: Int = try await db.read { tx in
  try tx.oneValue("SELECT count(*) FROM \"stories\"")
}

let story: (name: String, made: Date)? = try await db.read { tx in
  try tx.row("SELECT \"name\", \"made_at\" FROM \"stories\" WHERE \"id\" = \(id)").map {
    (try $0["name"], try $0["made_at"])
  }
}
```

- To SwiftPM `https://github.com/at-least/one-sqlite.git`, which needs no key of GitHub's, and
  `git@github.com:at-least/one-sqlite.git` are one package, so each package of a build may give either address. The
  repository's former address, `at-least/OneSQLite`, is another package to SwiftPM, and a build that holds both is
  refused. With 0.16.0 at the former address beside 0.17.0 at the new one SwiftPM says "multiple packages ('one-sqlite',
  'onesqlite') declare targets with a conflicting name", and with 0.17.0 at both "multiple similar targets 'CSQLite',
  'OneSQLite', 'OneSQLiteTesting' appear in package". To mend it, change the former address to one of these two in every
  package of the build that still gives it.
- SwiftPM checks the package out to `.build/checkouts/one-sqlite`, named by the address. A program that calls `swiftc` by
  itself on a file that imports a module built on OneSQLite gives it
  `-Xcc -fmodule-map-file=.build/checkouts/one-sqlite/Sources/CSQLite/include/module.modulemap`; without it `swiftc` says
  "missing required module 'CSQLite'".
- An open says what is expected at the path, so a path written wrong is never taken for an empty database: `.mustExist`
  throws `SQLiteError.noFile` where no file is and `.emptyFile` where an empty one is; `.mustBeNew` makes the file and
  throws `.fileExists` where anything is, also when another process made it a moment before, but `.logWithoutDatabase` where
  a file of no bytes is beside a log that is not empty; `.madeIfMissing` opens the database that is there, and makes one
  where no file is or an empty one. An empty file can be what is left of a database: "An empty file without a log" below
  lists what it can be, and has the steps. The words of `.emptyFile` and of `.noFile` say what to do at once. So a program
  that catches it stops and tells its user: it does not delete the file, and opens it as `.madeIfMissing` by itself only
  where it is sure that no database it needs was at that path: "Tell a first start from a lost database" below says how an app
  can be. A new file has the permissions SQLite gives it, 0644 less the
  process's umask. A journal (`-journal`) left beside a missing or an empty file is deleted where a database is made there,
  and otherwise left as it is, but for that of a first start that was cut short, as the documentation of
  `SQLiteError.emptyFile` says. An open throws `.cannotOpen` where another program puts another file at the path meanwhile,
  moves or deletes the one that is there, points a link in the path elsewhere, or deletes or replaces the log or the `-shm`
  file: the writer and the readers open these one after the other, and would have two. The words say which of these it was,
  the end of the refused open leaves the log at the path as it is, and "A file that was replaced during the open" below has
  the steps. Where another program takes the file out of WAL meanwhile, the words say that, and the file can be opened again
  once it leaves it alone. So a program that puts a database in another's place has every program close that one first.
  Where a database was moved or renamed, take the steps of "Before you open a database that was moved" below before a
  program is given its new path.
- A file that has bytes and is no database is refused as `.cannotOpen` too, as `.mustExist` and as `.madeIfMissing`, and is left
  as it is. Its words say what to do at once, and "A file that is no database" below has the steps.
- A database that this process may read and can write nothing to is refused by every kind of open, as `.cannotOpen`, so that no
  program says that it is up and then fails at each write. A write needs the log (`-wal`) and the `-shm` file as well as the
  database's own: it is refused where one of the three may only be read, and where a folder or a pipe is at the path of the
  log or of the `-shm` file. So is a database with a folder or a pipe at the path of its journal (`-journal`), and one that is
  not in WAL with a journal there that this process may not read and write: that can be what brings the database back whose
  program was killed in a write, and is to be kept. The words name the file, whose it is and its permissions, or what stands
  there. The open changes no row and deletes nothing, and changes no byte of a database that is not in WAL: it asks all this
  before it puts the database into WAL. Where nothing is at the path, an open that would make the file looks before that at
  what is beside the path, and makes none where SQLite could not use it. The documentation of `SQLiteError.cannotOpen` says what can still refuse an open after
  that. A folder that this process may not write is no hindrance to a database in WAL while all three files are there. It is one
  where the log or the `-shm` file has to be made, and to each database that is not in WAL. That another program is writing at that
  moment is none either, and the open does not wait for it.
- **An open holds the write lock for a moment**, by which it asks whether it can write, though it writes nothing. A connection that
  waits for no lock can meet "database is locked" then, as the `sqlite3` program does unless it is told to wait. Give each other
  program that writes to the database a wait: `.timeout 10000` in `sqlite3`, and `PRAGMA busy_timeout = 10000` or
  `sqlite3_busy_timeout` in a program that has SQLite of its own. The databases of this package wait already.
- A log (`-wal`) that is not empty beside a missing or an empty file is refused by every kind of open, as
  `SQLiteError.logWithoutDatabase`, and the log is left as it was. A database was there, and the log may hold its last
  writes, which SQLite would delete with the log as it makes a new database at that path. The error carries the log's
  path. Its words say what to do at once, and "A log without its database" below has the steps that bring the rows
  back. So a program that deletes a database closes it first, and deletes the file before the log, where the close
  left one: stopped between the two, it leaves what every open refuses until the log is deleted too. In the other
  order it leaves a file without its last writes, or a damaged one, which can open as if it were whole.
- The package deletes no database file. One that `.mustBeNew` or `.madeIfMissing` made is left where the open then
  fails, empty or as a database with no table. Where the caller's first write into it fails, the caller calls `close()` and removes the
  file, and then the log (`-wal`), where one is left: a close that could not copy the log into the file, as on a full
  disk, leaves it.
- `write` is one `BEGIN IMMEDIATE … COMMIT`, rolled back when the body throws. Writes run one at a time, in the order
  called, but for those of the turn that the next point has. Inside it: `execute` (returns the count of rows its
  statement changed), `insert` (returns the id of the one row its INSERT made, read with a RETURNING of the rowid it
  adds, or of the row updated where its ON CONFLICT … DO UPDATE updated one in place of the insert; an INSERT that may
  insert none, by OR IGNORE, ON CONFLICT DO NOTHING or INSERT … SELECT, is run with `value` and a RETURNING of the id,
  `let id: Int64? = try tx.value("INSERT … ON CONFLICT DO NOTHING RETURNING \"id\"")`, which gives nil where no row was
  inserted), and everything a read has.
- `db.write(turn: .beforeOrdinaryWritesThatWait) { tx in … }` goes before the writes that wait and were called without
  that argument, and after those with it that wait already. It never interrupts the write under way, and one that waits
  for another program's lock is under way: every other write waits behind it, of either turn, for the `busyTimeout` of
  the open at the longest, and no longer than its caller does: once that one is cancelled, the wait ends within about a
  tenth of a second, but for SQLite's own tries for the log's index, as said below of a read's limit. The turn is for a
  write that a person waits for, as at the press of a button, in a program that has many others waiting. The ordinary
  ones wait without end where writes of that turn come without a pause, so work that comes by itself does not take it.
  **A write of that turn does not see what the writes that it goes before will write**: one that deletes a row which a
  waiting write inserts changes 0 rows, with no error, and the row is there afterwards. Where it depends on one of them,
  await that one first. `writeWithoutForeignKeys`, `vacuum()`, `emptyWriteAheadLog()` and `pagesWritten()` have no such
  argument and wait among the ordinary writes, so a write of that turn goes before them too. A waiting write of either
  turn that is cancelled never runs, and `close()` lets every write called before it, of either turn, run to its end.
- Any number of calls may wait for the writer, or for one of the four readers: none is refused for their count. Each
  waiting call is kept in memory with what its body captured, and its caller waits for it, so the program's own callers
  bound them. The caller of one that is cancelled goes on at once, and what its body captured is let go then. A small
  entry that holds nothing of the caller's stays until its turn, which for an ordinary write may not come while writes
  with the turn `.beforeOrdinaryWritesThatWait` come without a pause. A program that starts writes faster than the
  writer ends them, such as one that makes a task for each message it receives, awaits each write before it starts the
  next, or keeps a fixed number under way: otherwise its memory grows with what waits. Many small writes that belong
  together are one `write`, which also syncs once.
- `read` is one snapshot, taken when the body starts: a read whose body asks nothing still waits for a reader and
  opens a transaction on the file. A read and a write never wait for each other: a read called while a write is under
  way has the rows before it, so a screen that shows what was just written awaits the write first, or takes the rows
  the write's own body read and returned. Four reads run side by side (`db.readerCount`), and a fifth waits for one of them.
  Inside it: `rows` and `row` (at most one row, a second refused), `values`, `value` and `oneValue` for a statement of one
  column, and `prepare`, which checks a statement against the schema, runs nothing and returns the names of the result's
  columns: what a test that prepares every statement of a program calls, and how it holds that `execute` is given one that
  returns none and `value`, `oneValue` and `values` one of a single column.
- `value` is nil for no row and for NULL, which `row` tells apart. `oneValue` is for a statement that always gives one row,
  a count, a `PRAGMA user_version` or a RETURNING of one row, and is no Optional: no row is `SQLiteError.noRow`, and a NULL
  is `SQLiteError.noValue`. `max()`, `min()`, `avg()` and `sum()` over no rows give one row with a NULL: they are read by
  `value`.
- `tx.forEachRow("SELECT …") { row in … }` is taken instead of `rows` and `values` where nothing bounds how many rows come:
  a whole table, a log, an export. Those two hold every row in memory at once, and this one gives the closure one row after
  the other and keeps none. It is in a read and in a write alike, and takes a RETURNING too. The closure may run other
  statements of the transaction, also the same one, and an error that it throws leaves the call. No further row comes once the
  limit of `db.read(within:)` has passed between two rows. Whichever call reads the rows, a long write holds back every other
  write, and a long read keeps the log from being emptied.
- The closure of `tx.forEachRow` inside a write may write to every table but those that its statement reads. For these it is
  refused by `SQLiteError.writeOfWhatIsRead`, also where a trigger or a foreign key's action makes the write: SQLite does
  not say whether a row so written comes again. So is an `ALTER TABLE` of one of them, and every write where a PRAGMA, such as
  `PRAGMA foreign_key_check`, gives the rows. The closure of a RETURNING may write to every table, also to the one that its
  statement changed. The DROP of any table, index or column is refused by SQLite itself until the call has returned. What
  SQLite does not tell is not refused, and a closure that inserts rows there may be given them without an end: a write to the
  `content=` table of an FTS5 index that is read, where a closure may mark what a search found; and the change of
  `sqlite_sequence` by an INSERT into a table with AUTOINCREMENT. The documentation of `forEachRow` has every case. To change
  the rows of the table that is read, read it in parts by its key with `rows`
  (`WHERE "id" > \(last) ORDER BY "id" LIMIT 1000`) and write between two parts.
- The schema's version is kept in `PRAGMA user_version`, read and written inside the write that makes the change:
  there is no migrator.
- `db.vacuum()` rebuilds the file to the size its rows need, after a large deletion: SQLite runs VACUUM in no
  transaction, so no body can. It returns whether the file has that size already: false while a read under way still
  needs the log, and then a later write brings it. An error in that copy has the step `vacuumCheckpoint`: the rebuild
  was committed. It looks for lost files before it begins, and rebuilds nothing and throws where one is or was lost, or
  a call has met a damaged one. The log file beside it (`-wal`) keeps the size of the largest write, the vacuum's
  included, until `db.emptyWriteAheadLog()` cuts it or `db.close()` removes it.
- `db.writeCopy(to: path)` writes a copy of the whole database into a new file, with every write that returned before the
  call, and in one file with no log beside it. A reader makes it, so writes go on meanwhile. It is made by the connections
  that are open already, so a program can save its database with it when the file at the path was deleted, moved, replaced or
  emptied; what such a copy can lack stands under "Watch the files of an open database" below. It never writes over anything:
  a path where something is, an empty file too, is refused. It returns once the copy is synced, and until then the file at the
  path is no copy to use. Where it throws it has taken away the file that it made, or the error's words say why
  not, but for one that SQLite wrote to its end and whose folder the system could not sync: that one stays, as the program can
  be the last to have the rows, and `copyIsThereAlthoughTheCallThrew` of the error's `SQLiteFailure` is true. A power cut may
  still take it away. Only its owner may read the file.
- `db.lostFiles()` says which of the database's file, its log and its `-shm` file the path no longer leads to, and how
  each was lost: nothing is at its path any more, another file is there, or it was emptied. It is empty where all is
  well, but also where the file or its log was written over in its place, as by `cp`, where the log was cut, where the
  file was cut and has bytes left, and where a file that was emptied has bytes again. No call of this package copies the
  log into an emptied file. The ordinary write of another program can do so within a tenth of a second, where that uses
  SQLite by itself or has the version 0.29.0 or an earlier one of this package. Each read and each write makes this look
  by itself as its body ends, as the next point says, so a program calls this for the time in which it makes none. It
  reads no row and waits for no write. It waits where all four readers have a read under way. `tx.lostFiles()` says the
  same inside a body, on the connection that the body has, and waits for nothing: it is for a body that looks before it
  does something that no rollback takes back ("Watch the files of an open database" below).
- **Once a file of the database was lost, or a call has met a damaged one, every `read`, `write` and
  `writeWithoutForeignKeys` is refused**, for every database and with no way to switch it off: by
  `SQLiteError.filesAreLost`, whose `step` says what was not done, or by the error of the damage. The call in whose body
  it happened gives no value and keeps nothing, also where that body caught the error of the damage. Where the body
  threw an error of its own, as that a row is not there, the caller gets the loss or the damage in its place: what was
  read in such a database is no answer. A call that is made after that does not begin, one that waits for its turn is
  refused as its turn comes, and one that waits for another program's lock ends that wait. Where the system does not
  answer the look, the call throws that, keeps nothing, and the next one is tried as ever. Left is a file that is lost
  between the look and the commit, and damage that SQLite meets once the commit has begun: that write returns, and the
  next call is refused. A file that is back at its path ends none of this: after a loss only a person's word does
  (`db.forgetLossMetOnAPersonsWord(_:)`), and after damage only a new open. `db.readToRescueRows` and
  `db.readToRescueRowsByTheWriter` go through all the same, and are for the steps alone by which rows are saved.
- `db.damageMet` is the error of what a call on this database met first of a damaged file, and nil where none has met one: also
  where the body of a read or a write caught that error itself, and where the caller had gone by then and was told nothing. It
  waits for nothing and asks neither SQLite nor the system, so a program can ask it each second beside `db.lostFiles()`. Nil
  does not say that the files are whole: what no call has read is not known. Once it is not nil it stays so.
- `db.lossMet` is what the looks on this database found of lost files, whichever call made them, and nil where none has
  found one. It waits for nothing either. Once it is not nil it stays so, also where every file is back at its path, as
  another program can have written there meanwhile: reads and writes are refused then, and `db.close()`, `db.vacuum()`
  and `db.emptyWriteAheadLog()` do nothing. Its `aCopyCanLackRows` says whether a copy that is written now can lack
  rows. Only `db.forgetLossMetOnAPersonsWord(_:)` has the database forget it, which a program calls where a person says
  that nothing was lost, and never by itself ("Watch the files of an open database" below).
- `db.emptyWriteAheadLog()` copies the log into the file and cuts the log to no bytes, with the database open: what a program
  calls after a write that removed a text nobody is to read any more ("Remove a text from the file and its log" below). It
  waits for the reads that have begun, those that take their rows from the file alone too, and does neither where a file is
  or was found lost, or a call has met a damaged one.
- What a write cost, for a test that bounds it, is the difference of two counts taken before and after it:
  `db.pagesWritten()`, the pages written to the log since the file was opened, each `page_size` + 24 bytes there (an
  UPDATE that sets the value which is there already writes none but for an index of that column, though `execute` counts
  its rows); and, inside a `write`, `SELECT total_changes()`, the rows changed, those of triggers and of a full-text
  index's own tables included (in a `read` it is 0: a reader changes none). Taken twice inside one `write`, the
  difference is the rows its INSERTs, UPDATEs and DELETEs touched in between, a row set to the value it had included. A
  change of the schema or of `user_version` counts none, but for two. The DROP of a table that a foreign key refers to
  deletes the table's rows first, and SQLite counts them; so does the DROP of one that has a deferred key, while a
  deferred reference of any table is broken; neither does inside `writeWithoutForeignKeys`. And a full-text index writes
  rows into its own tables as it is made. Rows put into it wait in memory at first: most changes of the schema, of
  whichever table, a REINDEX, with a name or without, and an ANALYZE of a table or an index may make the index write its
  waiting rows, which are counted then. `execute` returns 0 for each of these. These two tell what was written. That the
  work, a read's too, follows what it changes or gives, and not what is there, a test holds by the steps of
  OneSQLiteTesting's `statementsThatRan(on:_:)`: see "Ask a statement's plan" below.
- `close()` returns `.closed` once the file is no longer open here: the calls already made run first, a call after it throws
  `SQLiteError.closed`. **Where a file of the database is lost, or was found lost before, it closes nothing and returns
  `.stillOpen(lossMet:)`**, with what `db.lossMet` gives: the program may be the last to have the rows, and goes by "Watch
  the files of an open database" below. Where the system does not say whether a file is lost, it closes nothing either, and
  returns `.stillOpenAsTheLookFailed(error)`. A second call right after it meets the same, so the program makes none: a file
  may be lost, and "Watch the files of an open database" says there what it does. That a file was written over in its place,
  as by `cp`, no close sees by itself: it returns `.closed` then, but where a read or a write came upon the damage before.
  **Once a call has met a damaged file it closes nothing either**, and returns `.stillOpenAsAFileIsDamaged(error)`. The
  compiler warns of a call that drops the answer. `db.closeGivingUpLostFiles()` closes in every case, for a program that a
  person has told that its rows are saved, and for a test that has lost a file. Neither of the two calls writes into what is
  at the path of a lost file, or deletes it, nor copies the log into a file that is known to be damaged. A database never
  closed closes some time after its last reference goes, by the same look: where a file is or was lost, or a call has met a
  damaged one, it keeps its files open to the end of the process, and says so on the standard error, but where its last
  `close()` had told the program all of it. Where one of the two is called while a close is under way, it waits for that one,
  and the calls end together: `closeGivingUpLostFiles()` then gives up the lost files for the one under way too, so a program
  does not call it before a person has said so. It returns what it gave up, and nil where that was nothing. **`close()` waits
  for the calls under way without a bound**, and every other call is refused meanwhile. `close(waitingAtMost:)` waits so long
  and no longer, closes nothing where a call still runs then, and returns `.stillOpenAsCallsRun`: the database takes calls
  again, a copy too, and is closed later. A file that is lost while the connections close, after the close has looked, is
  told by `.takesNoCallsAndKeepsItsFilesOpen(why)`: no call goes through any more, the files stay open to the end of the
  process, and `endByTheOpenFiles` of "Watch the files of an open database" below gets out of them what was deleted.
  `close()` is awaited, so a `deinit` cannot call it, and there is none that blocks: inside a body it would wait for its own
  thread for ever. A test opens, runs, closes and deletes the file in one async function that takes the test as a closure.
- Until `close()` a committed write may be in the log file (`-wal`) alone, so the database is the file and its log
  together: a copy of the file without its log lacks those writes, a new table included. `close()` can leave the log
  there too, and tells nobody: its documentation says when it copies the log into the file and removes it, and what to
  call before a copy of the file alone. A program that ends without `close()` (a migration that runs and exits) leaves
  the log beside the file; nothing is lost, and the next open reads both.
- `writeWithoutForeignKeys` is a write for a migration that rebuilds a table others reference (create the new one,
  copy, DROP the old, RENAME): foreign keys are not enforced while its body runs, so the DROP deletes no child row.
  Every reference is checked before the commit, and a row left referring to nothing rolls it all back.
- `read(within: .seconds(10)) { tx in … }` is a read with a time limit, counted from the call. Past it a read still
  waiting for one of the four readers, or for another program's lock on the file as it starts, never runs its body; one
  that started has the statement SQLite is running stopped and every later one refused; the caller gets
  `SQLiteError.timedOut`, also where the body catches the error, and the reader serves the next read. A reader that waits
  for another program's lock lets go of that wait within about a tenth of a second, and serves the next read; only
  SQLite's own tries for the log's index, some ten seconds, go on to their end. Not stopped: the body's own Swift code
  (a body that asks SQLite for nothing more returns its value, however late), and one long step inside SQLite (the sort
  of a large result). A write has no limit.
- A caller cancelled before its body starts gets `CancellationError` at once and the body never runs, also where the call
  waits for another program's lock: the transaction that then begins is empty and is rolled back, or none begins, as the
  wait ends as that of a read past its limit does, and the calls behind it have their turn. A body that has started runs to
  its end (a read's limit apart), and its transaction commits or rolls back as it would have. `vacuum()`,
  `emptyWriteAheadLog()` and `writeCopy(to:)` have no body: once their turn has come they run to their end, their waits
  for a lock included, whether or not the caller is cancelled. A write that must run even though its caller was
  cancelled (one that corrects a row after the cancel) is called inside `withTaskCancellationShield` (Linux, macOS 27,
  iOS 27) or, on an older system, in a task of its own: `try await Task { try await db.write { … } }.value`.
- Every connection has a thread of its own, so a slow statement never holds one of Swift's cooperative threads. An open that
  the system gives no thread for one of the five throws `cannotOpen` with the system's reason, and leaves nothing open. The
  body runs on that thread, outside the caller's task: there a `@TaskLocal` has its default value and
  `Task.isCancelled` is false, with no error. Read either before the call, into a constant the body captures.
- A list interpolated for `IN (\(ids))` is one parameter whatever its length, the `json_each` and the JSON written
  for you. Its values are compared as they are: give a TEXT column a `[String]` and an INTEGER column an `[Int64]` or
  `[Int]`.
- A file SQLite cannot use is told by name on the failure that `cannotOpen` and `failed` carry: `isNotADatabase` (a
  file of another kind, found by the open unless it was overwritten since) and `isCorrupt` (damaged, found by the first
  statement that meets it). But with the `extendedCode` 267 `isCorrupt` says that a full-text index does not fit its table, and
  the file may be whole. The error's words say how to find that out, and what to do then. So a program does not restore a copy
  for that code by itself: each write since that copy is lost by it, and the index of a whole file is written anew
  with none lost. An empty file is neither: `.mustExist` refuses it by `SQLiteError.emptyFile`. `isNotADatabase`
  is false also of a folder, a pipe and a device, which `.mustExist` and `.madeIfMissing` refuse by `cannotOpen` with the
  code 21. `.mustBeNew` refuses them by `fileExists`, but by a path that ends in `/` as the system answers to it: Linux says
  of each such path that it is a directory, and that is `cannotOpen` with the code 14.
  What a refused open leaves at the path is said by the documentation of `SQLiteError.cannotOpen`.
- A full disk is `isOfAFullDisk` of the failure that `failed`, `cannotOpen` and `cannotWriteCopy` carry: nothing is
  damaged, and the call goes through once there is room, so a program can delete what it can spare and call again. Its
  documentation says what else can be full.
- An open that finds its log lost once its writer has opened it, as another program deleted it, throws `cannotOpen` with
  `failure.lostLog`, whose words say what became of the last writes and where the steps are: a program that has words of its
  own for a refused open says them too. No failure with `isNotADatabase` or `isCorrupt` has it, as what a reader of the open
  reads of a file without its log says nothing of the file: words of a program's own for one of the two need none for a lost
  log beside it. Which files the open lost is in `failure.filesChangedDuringTheOpen`, and `lostLog` has only what became of the
  writes. It is nil too where the file itself was moved, deleted or replaced meanwhile and is not back: its log
  may be lost with it, and the words of the failure name the file then.
- `failure.filesChangedDuringTheOpen` names, for each `cannotOpen` whose open saw its files change under it, which did, and how:
  `lost` has each that is not at its path any more, as the `SQLiteLostFile` that `db.lostFiles()` gives for an open database,
  `backAgain` each that was another or none for a time, and `notKnown` each of which the open could not tell;
  `aLinkLeadsElsewhere` says that a link in the path was pointed elsewhere. It is there beside another reason for the refusal
  too, as a lock: the words begin with the change, with what is not to be done now and with the link to the steps, and that
  reason comes last, for once they are taken. A program that starts again by itself asks this first: where it is not nil it
  opens nothing at the path again, and a person takes "A file that was replaced during the open" below; the one exception is
  the cache of the next point. A test has an open that loses its log or its `-shm` file by OneSQLiteTesting's
  `losing(_:duringTheOpenOf:)`. Nil says that the
  open saw no such change, and not that there was none: the property's documentation says what an open does not look for.
- **Which of them can have taken writes along, `writesCanBeLost` of that value says.** The database's own file and the log
  can, as the rows are in these two: it is true where either is lost, was away for a time or is not known, and where a link
  leads elsewhere. The `-shm` file cannot, as it holds no row: where it alone changed, this is false, and the next open reads
  every row that is in the file and the log. A program whose rows can be read again from elsewhere, as a cache, so makes its
  database anew at a new path where it is true, and keeps it where it is false. It opens the kept one again by itself only
  where it knows that no other program has it open, and that it has not itself: by two `-shm` files two of them write over
  each other's rows. A file that was written over in its place meanwhile, as by `cp`, is named by none of this.
- What a program does by an error's values is tested without the failure itself, which often is hard to bring about:
  OneSQLiteTesting's `errorOfACall(.statement("SELECT …"), extendedCode: 11, onDatabaseAt: path)` gives the
  `SQLiteError` that a statement throws on a damaged file, with every value and the words that it has then, and
  `errorOfAnOpen(extendedCode: 14, ofDatabaseAt: path)` that of an open. An open whose files changed is
  `errorOfAnOpen(whoseFilesChanged:besides:ofDatabaseAt:)`. A code that no such call can throw is refused.
  `refusingTheLookForLostFiles(on: db) { … }` has `db.lostFiles()` and `tx.lostFiles()` fail in its body, as where the
  system refuses the look, and with them each `read`, `write` and `vacuum()`.
- **A second open is refused where it would mix two databases, or two logs of one, in this process.** Where a program has a
  database open, and another file is moved to its path while the `-wal` and the `-shm` file stay, SQLite takes the two for the
  other file's: at a second open of the path it cuts the `-shm` file, and as that one closes it copies the log over the rows of
  the other file and deletes it. Where the log alone was deleted, a second open makes a new one, and each of the two databases
  writes into its own, which no later open puts together. So both are refused by `SQLiteError.filesAreLost` with the step
  `.open`, or, where the deleted log had rows, by the code 522 of SQLite. No file is changed. In place of a deleted log the open
  leaves an empty one, which holds no row.
  - Its `looks` have one look, which names each lost file of the database that is open, and `log` is that one's. `db.lossMet` of
    that database has the loss from its own next look on, as by `db.lostFiles()`.
  - The rows are in the database that is open, so it is no reason to make one anew: they are read from there, by the steps of
    "Watch the files of an open database" below. The steps also hold where no call reaches that database any more, as where it
    was let go after a loss, or its `close()` answered `.takesNoCallsAndKeepsItsFilesOpen`: the process has its files open until
    it ends, and the path is refused as long.
  - Two databases of one process on the same file with the same log open as ever, and so does another file at the path where
    neither the log nor the `-shm` file of the open one is beside it any more.
  - Where no file of the open database is lost, as where a second name of its file or of its log was made, the refusal is a
    `cannotOpen` that names the path of the open one and says what to do.
  - It knows what this process has open through this package: not what another program has, nor what another copy of SQLite in
    this process has. A file that is put there in the moment between the look and SQLite's first statement is not seen either.
- A test that takes a file of an open database away, or has SQLite find damage, ends the database by `db.closeGivingUpLostFiles()`:
  one that is let go stays open until the test's process ends, with its files. OneSQLiteTesting's `whyDatabasesStayOpen(at: path)`
  gives why, for each at that path, so a test wants none of it at its end: `#expect(await whyDatabasesStayOpen(at: path) == [])`.
  It waits for each that was let go before, and does not see one that something still holds.
- That a foreign key refused a statement or a commit is told by `SQLiteFailure.isForeignKeyRefusal`, and not by a code:
  it is 1811, a trigger's, where a key with RESTRICT refuses the change of the row referred to, and 787 everywhere else, also
  where a row under the same key refers to nothing.
- SQLite does not say which foreign key refused a statement. `SQLiteFailure.foreignKeys`, and the error's words, name
  those that can have, often one, and of several first those from or to the table that the statement itself writes. They
  are told from the schema: the one that refused can be missing, and one that cannot be it for the rows there are may
  stand among them; the documentation of `foreignKeys` says of which kinds. Which row it was is told by
  `writeWithoutForeignKeys`, which runs no key's action and so names the rows that one would have mended too, and by
  `PRAGMA foreign_key_check`. That shows a row that referred to nothing before the statement at any time, and one that
  the statement broke only where its key is `DEFERRABLE INITIALLY DEFERRED`, read at the end of the body: a row refused
  at once is there no more.
- Where SQLite takes no parameter: `\(identifier: name)` writes a table's or column's name, quoted;
  `\(literal: 3)` writes an integer (`PRAGMA user_version = \(literal: 3)`); `\(sql: part)` joins a part kept as a
  `SQL` value, its values with it. Written `\(part)`, a `String` is a value there as everywhere: `SELECT \(part)`
  gives back the part's own text, with no error.
- `EXPLAIN QUERY PLAN \(sql: statement)` through `rows` gives a statement's plan, of one that writes too and in a read
  too: it runs nothing. A list's parameter is a table there (`SCAN json_each`), whatever index serves the rest. A test has
  the plan of every statement that a part of the program ran, and the steps it took, with no list of them, by OneSQLiteTesting's
  `statementsThatRan(on:_:)`: see "Ask a statement's plan" below.
- A column is read by its name, compared by its bytes: `n` is not `N`, and two spellings of one accent (`é` as U+00E9, or as
  `e` and U+0301) are two names.
- A column is read into the type the place asks for, so the place states one: `let n: Int64 = try row["n"]`, or
  `try row["n"] as Int64`. One converted as it is read states it on the closure, with no cast:
  `try tx.values("SELECT …").map { (lang: String) in try Lang(lang) }`, and the same after `value`. So stated, `values`
  refuses a NULL; with no type there, a converter that takes an Optional is given nil for it.
- A statement stays prepared after its call and is found again by its text, up to 128 on each connection, the one
  used longest ago dropped first: a loop of one INSERT parses it once.
- A `Date` is stored as the text `YYYY-MM-DD HH:MM:SS.SSS` in UTC, to the millisecond: it sorts as text and reads
  plainly in the `sqlite3` program. A column read as a `Date` must hold that form: any other text, or a number, is
  refused.
- Full-text search is SQLite's FTS5: `CREATE VIRTUAL TABLE … USING fts5(…)`, kept by triggers, read with
  `WHERE "notes_fts" MATCH \(term)`, the term being FTS5's query syntax. Its index keeps a deleted row's words in the
  file until it is told not to, once, when it is made:
  `INSERT INTO "notes_fts" ("notes_fts", "rank") VALUES ('secure-delete', 1)`.
  The column that has the index's own name is there for `MATCH`, for the index's commands, as the one above, and as the
  first argument of `highlight`, `snippet` and `bm25`. Read by itself it is NULL,
  where SQLite 3.55.0 as released gives a number (a fix that is carried, "Update SQLite" below).
- Fixed, not options: WAL, foreign keys enforced, every commit synced (`synchronous = FULL`), a deleted or replaced
  value's bytes overwritten with zeros (`secure_delete`, a full-text index apart; "Remove a text from the file
  and its log" below says when no file holds them any more). A body cannot change them; it sets only
  `PRAGMA user_version`. On Apple's systems a sync is weaker. SQLite calls `fsync` there, after which the drive may still
  keep the data in its own cache, as Apple's manual page fsync(2) says. It has the drive write the cache out
  (`F_FULLFSYNC`) only where `PRAGMA fullfsync` is on, which the package does not set. So on a Mac or an iPhone a commit
  that returned outlasts the end of the program, also a crash of it, but can be gone after a power cut or a crash of the
  system.
- A lock another connection holds is waited for, and then the call throws `SQLiteError.busy`, whose words say how long it
  waited; an open that met one throws `cannotOpen`, whose words say the same. The wait is one for every call and is set at
  the open, `SQLiteDatabase(path:file:busyTimeout:)`: a test of what a program does with `busy` opens its file with a short
  one, `.milliseconds(50)`, and one of what it does while a call waits begins that call by OneSQLiteTesting's
  `callWaitingForALock { try await program.save(note) }`, which returns once a call of a database that is made in there
  waits. It is given no database, so a program's type keeps its own private. `db.busyTimeout` reads the wait, so a test of
  the one a program sets need not wait it out; `PRAGMA busy_timeout` reads 0, as each connection waits by a handler of its
  own. One wait is SQLite's own and heeds no `busyTimeout`: where another process was stopped in the moment it changed the
  log's index (the `-shm` file), or a program writes the files without SQLite's locks, SQLite tries for some ten seconds,
  longer where the system stretches a process's timers, and then a call throws `SQLiteError.failed` and an open `cannotOpen`,
  with the code SQLITE_PROTOCOL (15).
- Not here, on purpose: a migrator, a query builder, record mapping, savepoints, custom SQL functions, `ATTACH`,
  temporary tables, in-memory databases, and observation: a caller that shows data another call may change reads it
  again when it wants it fresh. `PRAGMA data_version` is no shortcut for that here: SQLite counts it for each
  connection apart, and two reads may run on two connections.

The file is an ordinary SQLite file: the `sqlite3` program and other libraries read it while it is open here.
**But `sqlite3`, also as `sqlite3 -readonly`, deletes the log of a database whose file is empty**, and with it the rows that
the log alone has. It does so while a program has that database open, and where the path is a link to such a file. Without
`-readonly` it does the same where no file is at the path, and makes an empty one there. So a person and a script look at the
file first, by this function of the shell:

```sh
readDatabase() {
  # The path is the first word, and options come after it. With ./ before it sqlite3 takes no name for an option or a URI
  case $1 in /*) ;; *) set -- "./$@" ;; esac
  if test -f "$1" && ! test -r "$1"; then
    printf '%s\n' "$1 was not opened: it is there, and this user may not read it. That says nothing of a loss. Read it as the user that its program runs as." >&2
    return 1
  fi
  # wc says how many bytes the file has. SQLite takes one byte for none
  if test -f "$1" && test $(wc -c < "$1") -gt 1; then
    sqlite3 -readonly "$@"
  else
    printf '%s\n' "$1 was not opened: it is empty, is no file, or is in a folder that this user may not look into. The path is the first word, and options come after it. Look with sudo ls -l whether the path is right, and what is there, before you take any step. If the path is right and the file is empty or gone, end no program that has the database open, open it with nothing, and take the steps of https://github.com/at-least/one-sqlite#a-log-without-its-database where its log ($1-wal, or where $1 is a link, the path that it leads to with -wal after it) has bytes, else those of https://github.com/at-least/one-sqlite#an-empty-file-without-a-log" >&2
    return 1
  fi
}

readDatabase app.db "SELECT count(*) FROM sqlite_schema"
readDatabase app.db -json "SELECT name FROM sqlite_schema"
```

- Where the file is empty, not there or not to be read by this user, it opens nothing, leaves each file as it is, says so on the
  standard error, and returns 1. It ends no program.
- The path comes first, and is the name of a file: not an option, and no URI that begins with `file:`.
- A moment is left between the look and the open: a file that is emptied right then still costs the log.
- Of a file with bytes `sqlite3 -readonly` changes neither the file nor its log. Where no program has the database open it
  leaves a `-shm` file, and an empty `-wal` where there was none. `sqlite3` without `-readonly` copies the log into the file
  as it ends, where it is the last to have the database open, and deletes the log.
- Where this user may not write to the folder and no program has the database open, `sqlite3 -readonly` cannot make the `-shm`
  file and fails, with "attempt to write a readonly database" or, beside a log, "unable to open database file", and with its own
  exit status, not 0. That says nothing of a loss, and each file is left as it is: read the database as the user that its program
  runs as.
- It does not see that a log is another database's: `sqlite3 -readonly` then reads what that log says as this one's, with no
  error, and without `-readonly` writes that into the file.
- `sqlite3` by itself, given `file:app.db?mode=ro` as the path, does what `-readonly` does, and deletes the log beside an empty
  file too. By `file:app.db?immutable=1` it changes no file that is there, but reads no log: it gives older rows with no error.

## Tell a first start from a lost database

An app that makes its own database finds no file at its first start, and none after it has lost the database. The open cannot
tell the two apart, as the file is missing in both, and says nothing of it: `.madeIfMissing` makes a new database without a word,
and of a file that is there it does not say that a start was cut short before its tables were made. **A note does that the app
keeps outside the database**, and that says that the database was made once:

```swift
import Foundation
import OneSQLite

/// Opens the database of an app, and makes it at the app's first start alone. `note` is a file outside the database that says that it
/// was made once: where that is there, no file or an empty one at `path` is a lost database, and is thrown.
func openStore(at path: String, notedAt note: URL) async throws -> SQLiteDatabase {
  let wasMade: Bool
  // a note that is there and cannot be read is thrown: it is no first start
  do {
    _ = try Data(contentsOf: note)
    wasMade = true
  } catch CocoaError.fileReadNoSuchFile { wasMade = false }
  let db = try SQLiteDatabase(path: path, file: wasMade ? .mustExist : .madeIfMissing)
  if wasMade { return db }
  do {
    try await db.write { tx in
      let made: Int = try tx.oneValue("SELECT count(*) FROM \"sqlite_schema\"")
      if made > 0 { return }
      try tx.execute(
        "CREATE TABLE \"notes\" (\"id\" INTEGER PRIMARY KEY, \"text\" TEXT NOT NULL) STRICT")
    }
    // once the write has returned, and not before: a note of a database that was never made tells a loss at each start
    try Data().write(to: note)
  } catch {
    // the error is what the caller has to be told, also where a file is lost and this leaves the database open
    _ = await db.close()
    throw error
  }
  return db
}
```

- *The note is there*: the database is opened as `.mustExist`, and `SQLiteError.noFile` and `.emptyFile` are a lost database. The
  app makes none, and does as "Show an error to a person" below says of `.lost`.
- *It is not there*: the database is opened as `.madeIfMissing`, its tables are made where the schema holds nothing, and the note
  is written once that write has returned. An app that ends anywhere before the note finds its own database at the next
  start, with its tables or without, and writes the note then.
- **An app that is in use already has no note at the first start of the version that brings it.** It cannot tell a loss at that
  one start: it opens the database that is there and writes the note, and where the database was lost it makes a new one, as it did
  before. Only a log with bytes, which was left alone, is refused then too, as `logWithoutDatabase`.
- **After a loss each start throws for as long as the note is there.** Where the steps to which the error leads end in a new, empty
  database, whoever takes them moves the note away right before the start that is to make it, and not earlier: a start without the
  note makes a new database over what the steps can still save. Where they end in a database that was put back, the note stays, and the
  next start opens that one.
- The note is of the one database at that path, and belongs where it is removed and restored together with it:
  - *Both are removed*, as with the app or its data: the next start is a first one, and that is right. An app that deletes its
    database on purpose deletes the note first: ended between the two, it finds its database again, and tells no loss.
  - *The note alone is lost, or the database alone is restored*: the next start opens the database that is there, and writes the
    note again. Where the database is lost too before that start, the loss is not told.
  - *The note is restored without the database*, as on a new device from a backup that leaves the database out: each start tells a
    loss that was none. Such a backup leaves the note out too.
  - *Both are lost at once*, as with their folder or while the disk of both is not mounted: that looks like a first start. Where
    the database is on a disk of its own, keep the note on that of the app.
  - *The power is cut soon after the first start*, on a Mac or an iPhone. The note is written after the commit of the tables, but a
    commit that returned can be gone there after a power cut, as "Use" above says, and the note be there all the same. Where the
    file is gone too, or empty, each start tells a loss. It was none where nothing had been written into the database yet, and
    is one of what had been. Where the file is there without its tables, no start tells a loss: the database opens, and the app's
    first statement fails with "no such table". The app cannot tell either from another loss, so the steps are taken for both, and
    the note is moved away as is said above. A later power cut can take the last writes alone, and no start tells that. On Linux the
    commit is on the disk before the note is written, so the note alone can be gone, and the next start writes it again.
- A place that gives nothing also where it could not be read tells a first start where there was none. So the code above reads a
  file, and throws where that fails for any other reason than that no file is there.

## Show an error to a person

The words of a `SQLiteError`, its `description` and its `localizedDescription` alike, are for whoever runs or mends the
program: they name files, statements and steps. **They go whole into the program's log, and onto no screen of a person who only
uses the program.** That person can take none of the steps, and needs words of the app's own, by the kind of the trouble:

```swift
import OneSQLite

enum Trouble {
  case filesChangedDuringTheOpen, lost, noDatabase, damaged, indexDoesNotFit, heldByAnother, disk
  case notOpened, other
}

/// The first kind that is so, in this order: an open whose files changed can have the code of another kind beside that.
func trouble(of error: SQLiteError) -> Trouble {
  switch error {
  case .noFile, .emptyFile, .logWithoutDatabase, .filesAreLost: return .lost
  case .busy: return .heldByAnother
  case .cannotOpen(_, _, let failure), .failed(let failure), .cannotWriteCopy(_, let failure):
    if failure.filesChangedDuringTheOpen != nil { return .filesChangedDuringTheOpen }
    if failure.isNotADatabase { return .noDatabase }
    if failure.extendedCode == 267 { return .indexDoesNotFit }
    if failure.isOfDamagedFiles { return .damaged }
    switch failure.code {
    case 5, 15: return .heldByAnother
    // may not be written, failed as it was read or written, and full
    case 8, 10, 13: return .disk
    default:
      if case .cannotOpen = error { return .notOpened }
      return .other
    }
  default: return .other
  }
}
```

- `.filesChangedDuringTheOpen`, `.lost`, `.noDatabase`, `.damaged` and `.notOpened`, **and every
  `SQLiteError.cannotOpen` whatever its kind**: rows can be lost by a wrong step now. A database that is open can lose
  its files too, and each read and write throws a `.lost` from then on, or once a call has met a damaged one a
  `.damaged`, or a `.noDatabase` where the file's beginning is no longer that of a database. **Where the database cannot
  be made again from elsewhere, the app's words never tell the person to delete anything, to install the app anew or to
  start it again before the steps were taken** that the error's words name or link to. They say that the data cannot be
  opened now, that nothing is to be deleted, and whom to ask, who then reads the log.
- *A log that cuts a long message*, as macOS's unified log does after some 1,015 bytes, is given the words in several messages,
  each within what it takes and cut between two characters, as nothing of them may be lacking there. For a log that cuts them
  all the same, each refusal of an open that leads to steps begins with what was found, what is not to be done now and the link
  to the steps, all of it within 900 bytes of UTF-8 where the path that the program gave has no more than 200. Each byte that
  the path has more moves the end of the link back by one: by a path of more than some 300 bytes such a log cuts it off. After
  the link come the paths that the steps call `F` and `L`, and then the rest: what holds only where no database ever was at the
  path, what became of a log that was lost, and SQLite's own words. The logger of Apple's systems also shows `<private>` in the
  place of a text that is put into a message as the program runs, unless it is marked: `\(part, privacy: .public)`.
- *A store that can be made again*, as a cache, needs no steps for these: the program makes it anew by itself, at a new path,
  where no file and no log of the old one is and no other program has it open, and the person needs no word of it. Of
  `.filesChangedDuringTheOpen` it does so only where `writesCanBeLost` is true, as said above.
- `.notOpened`: the path, the folder, a file beside the database or the system refused the open, as the log says: a folder
  that is not there, a file that this program may not write, too many open files, no thread. The database can be there all the
  same, and another program can have it open.
- `.indexDoesNotFit`: the search does not work, and the rows may all be there. The error's words say how to find that out.
- `.heldByAnother`: another connection, of this program or another one, has the database. The person may try again, also where
  an open was refused so: the app opens it once more, and is not started again.
- `.disk`: the disk is full, fails, or may not be written. It is told so, and tried again once that is mended.
- `.other`: most are a mistake in the program, which nobody mends by trying again.

A third reader stands between these two: **whoever runs a server or a command, and sees what it prints as it does not start.**
They can take the steps, but they gave the path by an option or a setting, and the error's words speak of `.mustExist` and of a
call in Swift. So such a program catches `noFile`, `emptyFile`, `fileExists` and `logWithoutDatabase`, and prints words of its own:

```swift
import OneSQLite

/// What a command or a server prints where its database is not opened, for whoever started it. `setting` is what they gave the path
/// by, and `newOne` the command that makes a database. Nil: the error's own words are printed.
func words(of error: SQLiteError, setting: String, newOne: String) -> String? {
  let found: String
  var ifNoneEverWas =
    " Only if no database ever was at this path: correct \(setting), or make one with \(newOne)."
  switch error {
  case .fileExists(let path):
    return "\(setting) names \(path), where something is already: name a path where nothing is."
  case .noFile(let path, _): found = "\(setting) names \(path), where no file is."
  case .emptyFile(let path, _): found = "\(setting) names \(path), where an empty file is."
  case .logWithoutDatabase(let path, _):
    found =
      "\(setting) names \(path), where a log (-wal) may hold the last writes of a lost database."
    ifNoneEverWas = ""
  default: return nil
  }
  guard let steps = error.addressOfTheSteps else { return nil }
  return
    "\(found) Delete nothing, make no file there, start nothing that opens this path, end nothing that may have the database open, and look at it with no other tool, before you have taken these steps: \(steps) .\(ifNoneEverWas)"
}
```

- **Whether it may be started again, `error.openAgain` says**, for every error and with no look at the words. A server that its
  supervisor starts again and again goes by it as it ends:
  - `.notBeforeTheSteps`: a later start can go through and cost the rows that could still be saved, so nothing starts it before a
    person has taken the steps, but for the store that can be made again, above. It ends with a status after which the supervisor leaves it, as with `RestartPreventExitStatus=75` in a
    unit of systemd, and is started by hand once the steps are taken. The next start of the machine starts it too, unless it leaves
    itself a mark: before it ends it writes the error's words into a file whose name begins with `do-not-open`, in one of the folders in
    which `mayOpenTheDatabase` of "Watch the files of an open database" below looks before each open. The steps say when a person
    moves it away.
  - `.notBeforeSomethingIsMended`: no start goes through until a person has mended what the words name, as a folder at the path, a
    wrong path or a right that is lacking. No row is lost by a start, and none is of use: it ends with that status too.
  - `.canGoThroughByItself`: another connection's lock, too many open files, no thread, another journal mode for a moment. It ends with
    another status, and is started again.
- They name the program's own option, setting or command in the place of the call in Swift.
- *Of a lost file* (`db.lostFiles()`) each `SQLiteLostFile` has the same address, by the same name, and its `description` says what is
  not to be done now and has the link, within the same 900 bytes.
- They keep what is not to be done now, and give the address of the steps: `error.addressOfTheSteps` is the very one that the
  error's words have, for a `cannotOpen` too, and nil where they lead to no steps.
- **They do not give the address alone for an error of a database that is open.** With the `extendedCode` 267, of a full-text index
  that does not fit its table, and for a `cannotWriteCopy` with the code 1, of a definition by which SQLite cannot make a table or
  an index again, the error's words first say what to find out or to mend, and the steps are only for where the files are lost or
  damaged. So these errors' own words are shown, as the function above has it by its nil.
- **Of `noFile` and `emptyFile` they do not say that a new database is to be made**, but only where none ever was at that path:
  the program cannot tell that, and who makes one over a lost database can lose the rows that could be saved.
- The error's own words go whole into the log beside them, as they have the paths `F` and `L` of the steps. Every other refusal is
  printed by its own words.

## Remove a text from the file and its log

A write that deletes or replaces a text writes zeros where it stood, in its row, in every index and in the further pages
a long one took, but it writes them into the log. The log still holds the pages as earlier writes left them, and the file
holds the text until the log is copied into it. So the write is awaited, and then the log is emptied:

```swift
try await db.write { tx in
  try tx.execute("UPDATE \"notes\" SET \"text\" = NULL, \"sealed\" = \(sealed) WHERE \"id\" = \(id)")
}
try await db.emptyWriteAheadLog()
```

- When it returns, neither the file nor its log holds what the writes before it removed, and the cut of the log is synced
  as a commit is. One call serves every write awaited before it. The `-shm` file beside them holds page numbers and no
  text, and no rollback journal is kept.
- When it throws, the text may still be in both. `SQLiteError.busy` says what held the log: call again once that has
  ended. Nothing else is sure to empty the log later: the copy SQLite makes by itself of a log grown long leaves the log
  its size and its bytes, and `close()` does not say whether it could remove the log, which it cannot while another
  program has the file open.
- It waits for the reads under way, of every program that has the file open, and for another program's write, as long as
  any call waits for a lock (the `busyTimeout` of the open). Of this database it waits for each read that has begun, also for
  one that takes all of its rows from the file and none from the log. Every write waits behind it meanwhile, those of other
  programs too; reads go on, and one that starts once the log is copied is not waited for. A read that may last as long as
  that wait is given a shorter limit with `read(within:)`. Another program that is copying the log itself is not waited for:
  `SQLiteError.busy` comes at once.
- Call it after each open too: a program that ended between the write and the call left the text in the log.
- A full-text index keeps a removed word until it is told not to, as said above. Told only later, it still keeps the
  words removed before: `INSERT INTO "notes_fts" ("notes_fts") VALUES ('optimize')` takes them out, and then the log is
  emptied.
- A text removed by a program whose SQLite does not overwrite it (`secure_delete` off, SQLite's own default) stays in the
  file's free space: `db.vacuum()` rebuilds the file without it, and `db.emptyWriteAheadLog()` after it copies the
  rebuilt pages over the old ones.
- No call says whether a file holds such a text, as only a read of all its free space could. `PRAGMA freelist_count`, which
  a body may read, says how many whole pages are free, and nothing of texts: a page that this package has freed since its
  release 0.3.0 holds zeros, and a page still in use has free space where a removed text may stand. A program knows it
  from the file's history: it vacuums and empties the log once for a file that another SQLite, or a release before
  0.3.0, wrote to, and then notes that it did, in its `PRAGMA user_version` for one.
- What the package cannot reach is what no file holds any more. The file system does not overwrite the blocks it is given
  back: those of the cut log, those of a file a vacuum made shorter, and those of SQLite's temporary files, which have no
  name once open and are made for much that is not kept in memory (a large `VACUUM`, sort, DISTINCT or UNION, a statement
  that replaces much in many rows or through a trigger). A file system or a drive that writes a changed block to a new
  place (ZFS, btrfs, every solid-state drive) keeps the old one for a time, and a snapshot or a backup made before keeps
  what the files held then. Where those are to be unreadable too, the disk is encrypted, or the text is sealed before its
  first write.

A test of a program that removes texts uses `.product(name: "OneSQLiteTesting", package: "one-sqlite")`, a dependency of
the test target alone:

```swift
import OneSQLiteTesting
import Testing

// a file as another SQLite leaves it, the text of the deleted note in its free space
try executeWithoutSecureDelete("DELETE FROM \"notes\" WHERE \"id\" = \(id)", onDatabaseAt: path)
#expect(try filesHolding("words of the note", ofDatabaseAt: path) != [])
// … the program opens the file and does its work …
#expect(try filesHolding("words of the note", ofDatabaseAt: path) == [])
```

`filesHolding` reads the file and its `-wal`, `-shm` and `-journal`, and returns the names of those that hold the text. Where
the path is a link, they are the files SQLite uses: the link's target and the three beside it. It is for tests, as a process
that reads a file and closes it gives up the locks its own SQLite holds on that file: while the test's process has the
database open, no other process may. It does not show that a full-text index is clean: the index keeps each word apart, and
of some only the end, until it is told not to, as said above.

## Watch the files of an open database

Another program, a script or a person can delete, move, replace or empty the files of a database while a program has it
open. That program's reads and writes throw from then on, as "Use" above says, so it confirms nothing more into a file
that is gone, but for a write that had looked before the file went and commits just then. Who opens the path then does
not get this database, and what was written before can be gone with the end of the last program that has the lost file
or log open. The `-shm` file counts as well: it holds no rows, but by it alone the programs that have the database open
know of each other. Where it is lost, one that opens the path makes another, and the two write over each other's rows in
the one log. A program that makes no call for a while learns of a loss by `db.lostFiles()` alone, so one that runs for
long asks that, each second for one. It saves its rows in a copy while it still has them. Where the copy could lack
rows, and cost the program those that its memory alone has, it writes none, tells a person, and runs on until they have
its rows read:

```swift
import Foundation
import OneSQLite

/// The first line by which a check of the program's own said that the file is damaged, and nothing else: `db.damageMet` does not
/// know it, as a line is an answer and no failure. What a call met of damage is in `db.damageMet`, and each loss in
/// `db.lossMet`. Made as the database is opened, and given to `saveIfAFileIsLost` and to `end`.
actor DamageThatACheckFound {
  private(set) var line: String?
  func note(_ line: String) { if self.line == nil { self.line = line } }
}

/// Called until it returns true, each time a second after the last call has returned, or at once where a call has thrown and
/// `db.lossMet` or `db.damageMet` is not nil, and never twice at once. A file is lost
/// or damaged then, the work has stopped, and a person was told, with a copy written where that costs no row.
func saveIfAFileIsLost(
  from db: SQLiteDatabase, remembering check: DamageThatACheckFound, into folder: String
) async throws -> Bool {
  // no look where damage or a loss is known, as a look waits for a reader, which a long read can hold
  if db.damageMet == nil, db.lossMet == nil, await check.line == nil {
    do { _ = try await db.lostFiles() } catch {
      // it throws too where it found one file lost and was not told of another: `db.lossMet` has the loss then
      if db.damageMet == nil, db.lossMet == nil { throw error }
    }
    if db.damageMet == nil, db.lossMet == nil { return false }
  }
  // the program's own: it takes no more work, also no reads, and this returns when none is under way. The database refuses
  // each new one by itself, but what is under way has still to end before a copy is written, and a line of a check it does not know
  await stopWork()
  let steps =
    "take the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database"
  // asked after that wait, as what was under way can have met damage or a loss, and the files can have changed meanwhile
  var why: String?
  do { _ = try await db.lostFiles() } catch {
    why = "which files are lost by now could not be asked, so it could lack rows: \(error)"
  }
  let (line, met) = (await check.line, db.lossMet)
  let damage = db.damageMet.map { "\($0)" } ?? line
  // a copy lets go of rows in the memory first, and can lack them then, with no error
  if why == nil, damage != nil || met?.aCopyCanLackRows == true {
    why =
      "it could lack rows that the memory of this program alone has, and would take them out of there"
  }
  // last in each message, as the paths of a loss can be long
  let words = [damage, met.map { "\($0)" }].compactMap { $0 }.joined(separator: ", and ")
  if let why {
    await tellAPerson(
      "No copy was written: \(why). Do not end this program, and have it write no copy before a step says so: \(steps). It has seen this: \(words)"
    )
    return true
  }
  let copy = "\(folder)/saved-\(UUID().uuidString).db"
  do {
    try await db.writeCopy(to: copy)
    await tellAPerson(
      "A copy is at \(copy). It can lack rows, and another program can write after it, so do not end this one before a step says so: \(steps). It has seen this: \(words)"
    )
  } catch {
    await tellAPerson(
      "No copy to count on was written: \(error). Do not end this program, as it alone may have the rows, before a step says so: \(steps). It has seen this: \(words)"
    )
  }
  return true
}
```

- **A program has this function called at once where a read or a write throws and `db.lossMet` or `db.damageMet` is not
  nil**: its loop does not wait out the second then. The task whose call threw does not call it itself, as `stopWork()`
  waits for that task's end. That call is not tried again, as each one throws until the steps are taken, and nothing of
  it was kept. No call needs a question of the program's own before it, in its body or after it for this, but in the
  body that does something which no rollback takes back, as the example of a server below says.
- The work stops before the copy, though each new read and write is refused by then: those that have begun go on to the
  end of their bodies, each such read can take the place of rows that the memory alone has, and a write that is
  committing can end after the copy has begun, which then lacks it. After a line of a check the database refuses
  nothing, and the program alone stops its work.
- **No copy is written where a call or a check has met a damaged file, or where `aCopyCanLackRows` of `db.lossMet` is
  true**, as where the log or the `-shm` file is lost and the file is at its path still. **Nor is one once a look has
  named no file after one was lost**: the file can have come back with what another program wrote, also where it is gone
  again by now. Nor is one where the look after the wait throws, as where the call was cancelled. Another program can
  have written over rows then, which are in the memory of one connection of this one alone. `db.writeCopy(to:)` lets go
  of the memory of the connection that writes the copy before it reads, so the copy would lack such a row with no error,
  and the row be gone from the memory too. The rows are read first, by the steps below, and the copy comes after that.
  The program counts as one that has lost a file all the same: all that is said here of such a program is for it too.
- All of this is asked once more after `stopWork()` has returned: a read that ends during that wait can have met a
  damaged file, a write can have seen another loss, and another file can have come to the path. What was found before
  the wait counts on: the database keeps it.
- The program notes no loss, as the database does, whichever call finds it: a read or a write as its body ends,
  `db.lostFiles()`, `tx.lostFiles()`, `db.vacuum()`, `db.close()` or `db.emptyWriteAheadLog()`. **Once this function has
  returned true, the program goes on calling `db.lostFiles()` each second**, as another file can come to the path and go
  again, and tells a person where `db.lossMet` has more than they were shown, by `LossesShown` below.
- `check` is one `DamageThatACheckFound` for each database, which the program makes as it opens it and gives to both
  functions, this one and `end` below. One thing alone is for the program to note there, at once, by `await
  check.note(line)`: a line of a check of its own that says that the file is damaged. A line of `PRAGMA integrity_check`
  is an answer and no failure, so `db.damageMet` does not know it. From then on this function does all that is said here
  at its next call. The program keeps no mark of a call that failed by a damaged file: `db.damageMet` tells that.

  **A line of one of the two kinds that step 5 of "A file that was replaced during the open" below excuses is not
  noted**: it does not say that the file is damaged, and `check` never takes back what it was given, so the program
  would stop its work for good over a whole file. The program works on, and tells a person of the line. That step says
  for each kind what is done about it: a full-text index is written anew by the program itself, while it runs. It also says
  that a check without a number ends at 100 lines, with such ones alone where there are so many: `answerOfTheCheck`, in the
  code below, asks for all, keeps few, and gives the line that is to be noted as `damage` and the others as `excused`.

  **Before its own `PRAGMA integrity_check` or `quick_check`, and in the same `db.read`, a program runs a small query of
  each full-text index, and passes over that query's error**: SQLite can else call a sound index wrong once another
  connection has written to it, also one of this same database. An index that is broken is told by the check all the
  same:

  ```swift
  import OneSQLite

  let (damage, excused) = try await db.read { tx in
    // this line once for each full-text index, with the name of that index in the place of notes_fts
    _ = try? tx.values("SELECT \"rowid\" FROM \"notes_fts\" LIMIT 1") as [Int]
    return try answerOfTheCheck("integrity_check", by: tx)
  }
  ```

- `folder` is another one than the database's, best on another disk: what took the files can take the copy too.
- Where the call for the copy throws, a file can be at the path all the same, as said under "Use" of
  `copyIsThereAlthoughTheCallThrew`, and the words of the error say so then. The program leaves that file there and tells the
  person of it, as the code does. The person keeps it, has the program write another copy to another disk, in the way that is
  said below, and does not count on the first alone.
- The program runs on after that, and does not call `db.closeGivingUpLostFiles()`, by which what it alone has is gone.
  After a line of a check it does not call `db.vacuum()` either, which can write the log into a file that was cut short.
  `db.close()`, `db.vacuum()` and `db.emptyWriteAheadLog()` look for a lost file first, and do nothing where one is, or
  was found lost before, also where every file is at its path again. A program that meets a loss by one of them has its
  loop call the function above at once, as after a read or a write that threw. It does not end itself: a supervisor
  would start it again, and it would open what is at the path now. What it does where it is told to end all the same
  stands below.
- **The log stays as it is once a look has found a file lost**: no write is begun that would add to it, and none begins
  it anew over what it has, as that was copied into a file that can be the one that is gone. A write that was committing
  as the file went can still have added its rows. Into a file that was emptied SQLite copies nothing: that one stays
  empty, and `db.lostFiles()` goes on naming it, for as long as no other program writes into it. That the files are
  found again changes nothing in this: only the call that the point on three files below names has the reads and the
  writes go through again, and the log begin anew.
- `db.lostFiles()` throws where the system does not answer what is at the path of one of the three files, or how long
  the database's file is that the program has open, as where the disk or the network fails for a moment. It throws so
  too where the same look found another file lost: `db.lossMet` has that loss by then, and the function above goes on
  with it in the same call. Where the function itself throws, no loss is known, and the error does not say that no file
  is lost: the loop catches it, tells a person once, runs on, and asks again a second later. The look after `stopWork()`
  is caught by the function itself, which then writes no copy and says so to the person. `db.close()` returns
  `.stillOpenAsTheLookFailed(error)` then, and has closed nothing. The system does not take that back a moment later, so
  no program calls `db.close()` again at once. One that is told to end does so by `end` below. One that runs on, and
  only wanted to close, tells a person, keeps the database open and its loop on it, and calls `db.close()` again once a
  look of that loop has answered and `db.lossMet` is nil. Where that is not nil, a file was lost before or since, and
  the code above has its turn. Until then its end can cost rows, as with a lost file.
- **Three files that are told as `.missing` can stand at their paths unharmed**: the program may not search their folder
  any more, or one above it, as after a `chmod`, and the system then shows it nothing there. It has the files open, but
  cannot tell this from files that are gone. So its reads and writes are refused, it does what the code above does, and
  goes by all that is said here of a lost file: `db.close()` returns `.stillOpen(lossMet:)` with the three, and closes
  nothing. The person looks at the folder first, by step 1 below, before anything is moved or copied. Once they say that
  nothing was lost, the program forgets the loss by `LossesShown` below, which ends the refusal of its reads and writes
  too, with nothing more to do for that. It counts as one that never lost any, begins the work again that `stopWork()`
  stopped, as the comment at `forgetOnAPersonsWord` says, and ends by `db.close()`.
- **`db.lostFiles()` does not see everything.** It stays empty where the file or its log was written over in its place, as by
  `cp`, where the log was cut or emptied, where the file was cut and has bytes left, and where a file that was emptied has
  bytes again, as the ordinary write of another program can copy the log into it within a tenth of a second: of one that uses
  SQLite by itself, or has the version 0.29.0 or an earlier one of this package. So never copy a backup over the file of a
  database that a program has open, but end every program that has it open first. And where a read, a write or
  `writeCopy(to:)` fails with "malformed", with "not a database" or with a disk I/O error of the code 522, `db.lostFiles()`
  names no file for that, but `db.damageMet` is set from then on: the code above stops the work, tells a person and returns
  true, as for a lost file, and writes no copy, as that can cost rows which its memory alone has. The next point says what
  the database does by itself then. Nor does `db.lostFiles()` name a loss from before the program opened the database. The
  open itself is refused there, with the code 522, where another program has pages in a log that is not the one at the path.
  Where that log had just been emptied, by `db.emptyWriteAheadLog()` or by SQLite, there is no page to tell it by, and the
  open succeeds.
- **Once a read, a write or `writeCopy(to:)` has failed so, the database keeps its log as it is by itself**, until it is
  closed, as the log can be the last place where rows are:
  - `db.emptyWriteAheadLog()` copies nothing, cuts nothing and throws, and `db.vacuum()` rebuilds nothing and throws,
    each with an error whose `isOfDamagedFiles` is true. `db.close()` returns `.stillOpenAsAFileIsDamaged(error)`, and
    closes nothing. SQLite copies no log into the file any more, and no write begins the log anew over what it has. Each
    read and each write is refused.
  - `db.emptyWriteAheadLog()` waits for the reads of this database that have begun, for no longer than the `busyTimeout`, and
    looks at what they met before it copies, at each try of a wait for another program's lock, and right before it cuts the
    log. So a program does not hold back or gather its reads around that call or around `db.close()`, and does not ask them
    what they met.
  - The code above does the rest at its next call, whichever call met the damage, also one whose body caught the error
    or whose caller had gone. A read that had begun by then goes on to the end of its body, and can let go of rows that
    the program's memory alone has, so the program's loop calls it at once then, as is said above: `db.damageMet` is set
    before the call throws. The answer `.stillOpenAsAFileIsDamaged` says the same. Where `db.damageMet` and `db.lossMet`
    are nil the program works on, also after an error for which `isOfDamagedFiles` is true: that is so of a full-text
    index, as the last point here says, and where a temporary file of SQLite's was cut, by the code 522. After damage
    the program does not end. It calls `db.closeGivingUpLostFiles()` only once a person says that the rows are saved:
    that closes the database, and copies and deletes nothing. A program that ends by `end` below, or that a person ends,
    needs no such call and no way to be told that.
  - The database does not know what another program alone has met, nor of damage that no call has come upon yet. Nor may
    it know by a line of `PRAGMA integrity_check` that says that the file is damaged, as that is an answer and no
    failure: a program that is given such a line notes it in `check`, as said above, and calls neither
    `db.emptyWriteAheadLog()` nor `db.close()`. A line of the two kinds that are not noted, as is said there too, keeps
    it from neither.
  - The code 267 is of a full-text index that does not fit its table. The file may be whole, so none of this is done for it:
    once the program has written the index anew, as the words of the error say, it goes on, empties the log and closes as
    before. Where the file is damaged as well, the check that those words ask for tells it.
- Give the program a way to be told five things by a person while it runs, before that is needed, as the code above
  gives it none: to stop its work, to write another copy to a new path, to do the reads of "Have a running program give
  its rows" below by a `db.readToRescueRowsByTheWriter` each, but those of its step 7 in one, and in a new one after a
  disk I/O error, as that step says, to do them by `askEachReader` below, and to forget a loss and begin its work again,
  by `LossesShown` below that. The first copy lacks what another program wrote after it, none is written where one could
  lack rows, one fails where a disk is full, and one of a file or a log that was emptied, cut or written over can fail
  or lack rows, which reads alone still give. Without a way, what only the program has is gone with its end.

  ```swift
  import Dispatch
  import OneSQLite
  import Synchronization

  /// What the readers of `db` give for one statement, and a line that begins with `--` for each failure, and where a reader may
  /// not have been asked. A row that one of them alone has in its memory is among it where no line begins with `-- not all
  /// readers`. A reader that cannot begin a read, as one that lacks the first page of the file, has its `-- a reader failed`.
  /// Each line is there once, by its bytes: two rows are equal as Strings where they differ by the spelling of an accent alone.
  func askEachReader(of db: SQLiteDatabase, _ statement: String) async -> [String] {
    struct Asked {
      var said: Set<[UInt8]> = []
      mutating func note(_ line: String) { said.insert(Array(line.utf8)) }
      /// The tasks whose read has begun. Each holds its reader until all are settled, so each has another one.
      var begun: Set<Int> = []
      var gaveUp = false
    }
    let asked = Mutex(Asked())
    let count = db.readerCount
    let unsettled = DispatchGroup()
    for _ in 0..<count { unsettled.enter() }
    let end = DispatchTime.now() + 10
    await withTaskGroup(of: Void.self) { group in
      for task in 0..<count {
        group.addTask {
          // a reader that cannot begin is free again at once, and can be given the next call too, so a task asks on
          for _ in 1...100 {
            let isLast = asked.withLock { $0.begun.count == count - 1 }
            do {
              let answer = try await db.readToRescueRows { tx in
                asked.withLock { _ = $0.begun.insert(task) }
                unsettled.leave()
                // a second is for a task whose call still waits, as another read holds a reader
                if unsettled.wait(timeout: .now() + 1) == .timedOut {
                  asked.withLock {
                    $0.note(
                      "-- not all readers were asked at once: end the other reads, and ask ten times in all, one call after the other"
                    )
                  }
                }
                return try tx.values(SQL(trusted: statement)) as [String]
              }
              return asked.withLock { for line in answer { $0.note(line) } }
            } catch {
              // on one line, as the error can name a statement of several, of which `--` makes only the first a comment
              let words = "\(error)".split(whereSeparator: \.isNewline).joined(separator: " ")
              let hasBegun = asked.withLock {
                $0.note("-- a reader failed: \(words)")
                return $0.begun.contains(task)
              }
              if hasBegun { return }
              // by the pages that a reader has it cannot begin, now and at each later call. All others were held by then, so it
              // was the one left. Any other error says nothing of that reader: a lock passes, and a call that is cancelled met none
              if isLast, case SQLiteError.failed(let failure) = error,
                failure.isOfDamagedFiles
              {
                return unsettled.leave()
              }
              // asking on is of no use, or takes long, as where each call waits its whole time for a lock
              if case SQLiteError.closed = error { break }
              if error is CancellationError || .now() > end { break }
            }
          }
          asked.withLock { $0.gaveUp = true }
          unsettled.leave()
        }
      }
    }
    return asked.withLock {
      if $0.gaveUp {
        $0.note(
          "-- not all readers are known to be asked: \($0.begun.count) of \(count) began a read, and a call that fails before that does not say which reader it met: end the other reads, and ask ten times in all, as another call can meet another reader"
        )
      }
      // by the bytes, as Strings that are equal have no order
      return $0.said.sorted { $0.lexicographicallyPrecedes($1) }.map {
        String(decoding: $0, as: UTF8.self)
      }
    }
  }
  ```

  The program makes one `LossesShown` as it opens the database. It calls `await shown.tellOfMore(in: db)` once
  `saveIfAFileIsLost` has returned true, and after each `db.lostFiles()` from then on, also after one that threw. **It
  calls `forgetOnAPersonsWord` only as a person tells it to, who has gone by the steps below to where they say that
  nothing was lost, and never by itself, also not once `db.lostFiles()` is empty again**: after a wrong word it works
  on, and its next copy of the log into the file, or its end, costs rows. The number ties the word to what the person
  has read: a loss that was found since is not forgotten by it.

  ```swift
  import OneSQLite

  /// What a person was shown of the losses of one database, each under a number, and the way by which they say of one that nothing
  /// was lost. Made as the database is opened.
  actor LossesShown {
    private let tellAPerson: @Sendable (String) async -> Void
    private var count = 0
    /// By their numbers, since the last one that was forgotten.
    private var shown: [Int: SQLiteLossMet] = [:]

    init(tellAPerson: @escaping @Sendable (String) async -> Void) { self.tellAPerson = tellAPerson }

    /// Called once `saveIfAFileIsLost` has returned true, and after each look from then on: tells a person where `db.lossMet` has
    /// more than they were shown.
    func tellOfMore(in db: SQLiteDatabase) async {
      guard let met = db.lossMet, met != shown[count] else { return }
      count += 1
      shown[count] = met
      await tellAPerson("Loss \(count): \(met)")
    }

    /// Called only as a person gives the number of a loss and says that nothing was lost, and never by the program itself. Once it
    /// has returned true the program calls `saveIfAFileIsLost` again each second, and works again once that has returned false.
    /// Where it returns false the work does not begin, and the person was told why.
    func forgetOnAPersonsWord(_ number: Int, in db: SQLiteDatabase) async -> Bool {
      guard let judged = shown[number] else {
        await tellAPerson(
          "Nothing was forgotten: no loss \(number) is remembered. Give the number of the last message that begins with Loss."
        )
        return false
      }
      do {
        switch try await db.forgetLossMetOnAPersonsWord(judged) {
        case .forgotten:
          // also what was shown while this waited: it can be of the loss that is forgotten, and a later loss that is equal to it
          // would then be told to nobody. One that was found since is told again, under a new number
          shown = [:]
          if db.lossMet == nil {
            await tellAPerson("Loss \(number) is forgotten on your word, and the work begins again.")
            return true
          }
          await tellOfMore(in: db)
          await tellAPerson(
            "Loss \(number) is forgotten on your word, but the work does not begin: a file was lost since. Take the steps again from the first, for loss \(count)."
          )
        case .notForgotten:
          await tellOfMore(in: db)
          await tellAPerson(
            "Nothing was forgotten, and the work does not begin: a file is lost now. Take the steps again from the first, for loss \(count)."
          )
        case .lossFoundMeanwhile:
          await tellOfMore(in: db)
          await tellAPerson(
            "Nothing was forgotten, and the work does not begin: a look has found a loss that you had not judged. Take the steps again from the first, for loss \(count)."
          )
        }
      } catch {
        await tellAPerson(
          "Nothing was forgotten, and the work does not begin: which files are lost now could not be asked. Say it again once that is mended: \(error)"
        )
      }
      return false
    }
  }
  ```

**A program can be told to end all the same** once it has lost a file or met a damaged one: by the SIGTERM of its supervisor, or
of a machine that shuts down, or by a command to quit. All that it still has is gone with its end, so it gives that first. The
whole way there is one function, also for a program that has lost nothing, whose end is `db.close()`. The `end` that it calls
stands below it:

```swift
import Foundation
import OneSQLite

/// What a check says of the whole file, for a program and in memory that no number of lines makes larger: the first line that speaks
/// of damage, by which it stops, and else the lines that say none, of which it keeps the first five and tells how many there are
/// more. Of those the file is whole all the same: a full-text index that is out of step, and a row that breaks a rule of its table.
/// `check`: `quick_check`, or `integrity_check`, which compares each index with its table too and takes longer.
func answerOfTheCheck(
  _ check: String, by tx: SQLiteReadTx
) throws -> (damage: String?, excused: [String]) {
  let kinds = [
    "malformed inverted index for FTS5 table", "fts5: ", "CHECK constraint failed in",
    "NULL value in",
  ]
  struct IsDamaged: Error { let line: String }
  // SQLite ends a check at 100 lines where it is given no number, and what stands behind 100 excused ones is then not looked at. It
  // looks at the pages first, and gathers all that it says of them in one text, up to the number. So one line is asked for first,
  // which a page that is wrong takes, and all lines only where that one was excused: no page is wrong by then.
  for most in [1, Int(Int32.max)] {
    var (excused, count) = ([String](), 0)
    do {
      let lines = SQL(trusted: "SELECT \"\(check)\" AS \"line\" FROM pragma_\(check)(\(most))")
      try tx.forEachRow(lines) { row in
        let line: String = try row["line"]
        if line == "ok" { return }
        guard kinds.contains(where: { line.hasPrefix($0) }) else { throw IsDamaged(line: line) }
        count += 1
        if count <= 5 { excused.append(line) }
      }
    } catch let found as IsDamaged { return (found.line, []) }
    if count == 0 { break }
    if most > 1 {
      return (nil, excused + (count > 5 ? ["and \(count - 5) more of these kinds"] : []))
    }
  }
  return (nil, [])
}

/// The way of a program from a SIGTERM, or from a command to quit, to its end. Called once, for whichever comes first. `path`: the
/// one that `db` was opened at. `watching`: the task that calls `saveIfAFileIsLost`, and after a loss `db.lostFiles()`, each
/// second. `highestKeys`, asked once the work has stopped: for each table whose highest rows are never deleted, and that no VACUUM can number anew as it has
/// a key, the statement that gives its highest key, and the highest that it ever gave. `rows`: what `end` is given as `rows`,
/// and the message that says which keys these are and which were left out. It is given the time that one turn of `end` has for
/// all of them, zero or less where there is none, and asks the database nothing. `theKill`: the moment of the SIGKILL.
/// `copyLasts`: the longest that a copy took of the database at its size now. `folders`: those of `end`.
func stopTheWorkAndEnd(
  _ db: SQLiteDatabase, at path: String, remembering check: DamageThatACheckFound,
  watching: Task<Void, Never>,
  highestKeys: @Sendable () async -> [(question: String, noted: Int)],
  rows: @Sendable (_ eachTurn: Duration) async -> (statements: [String], message: String),
  before theKill: ContinuousClock.Instant, copyLasts: Duration, into folders: [String]
) async -> Never {
  watching.cancel()
  await stopWork()
  // only now, as that task can be in its own call of stopWork()
  await watching.value

  // Whatever the program itself takes its time for comes before the look, as a file can be lost meanwhile
  let keys = await highestKeys()
  let noCheckFoundDamage = await check.line == nil
  // What a look finds is in `db.lossMet`. Where it throws nothing is known, and `end` looks again and tells the person
  func noFileIsLost() async -> Bool { (try? await db.lostFiles()) != nil && db.lossMet == nil }
  // The path is opened anew right after it, with nothing in between: where a file is lost there is nothing to ask at the path, and
  // the close of another file that is there would still write into it
  var isSound = await noFileIsLost() && noCheckFoundDamage && db.damageMet == nil

  var toTell: [String] = []
  if isSound {
    // An older file that was copied over this one is no lost file: by it a key is lower, or, where rows were written since, the
    // check finds pages that do not fit. An older copy with the same keys shows neither. Both are asked by a second database at the
    // same path, whose memory is empty: a reader of `db` can have in its own memory the newer pages, and would answer from there
    // that all is well. So `db` is asked nothing here, and keeps what it has.
    var second: SQLiteDatabase?
    questions: do {
      // It writes nothing into the file that `db` has open. An older copy that is not in WAL, as `writeCopy(to:)` makes it, is
      // refused as locked, by `db` itself
      let asked = try SQLiteDatabase(path: path, file: .mustExist, busyTimeout: db.busyTimeout)
      second = asked
      // A file can have been lost since the look. An open beside the log or the `-shm` file of `db` on another file is refused.
      // So `asked` has the file and the log of `db`, and its close leaves both as long as `db` is open, or it has no file of `db`,
      // and its close copies the other file's own log, if any, into that file. Where a file is lost by now it is asked nothing, and
      // closed below
      guard await noFileIsLost() else {
        isSound = false
        break questions
      }
      let (lower, answer) = try await asked.read { tx in
        var lower: [String] = []
        for key in keys {
          let highest: Int? = try tx.value(SQL(trusted: key.question))
          if (highest ?? .min) < key.noted {
            lower.append(
              "\(key.question) gives \(highest.map { "\($0)" } ?? "none"), and gave \(key.noted) before"
            )
          }
        }
        return (lower, try answerOfTheCheck("quick_check", by: tx))
      }
      toTell = answer.excused
      let damage = lower + [answer.damage].compactMap { $0 }
      if !damage.isEmpty { await check.note(damage.joined(separator: "; ")) }
    } catch {
      // Whichever error it is: an open that is refused has not said that the file is whole. The look has a file that was lost since
      // the last one noted in `db.lossMet`, as it can be back by the time that `end` looks
      _ = try? await db.lostFiles()
      await check.note(
        "the file at \(path) could not be opened and checked before the close, as where an older copy was written over it: \(error)"
      )
    }
    // it has no row that `db` has not, and by `close()` it would stay open where it met damage
    await second?.closeGivingUpLostFiles()
  }

  if isSound, await check.line == nil {
    // once, and never again: whatever else it answers, `end` is the way out
    switch await db.close() {
    case .closed:
      if !toTell.isEmpty {
        await tellAPerson(
          "The database was closed, and its check says: \(toTell.joined(separator: "; "))")
      }
      exit(0)
    // `end` asks for each of these itself. That calls still run no `close()` says that has no bound
    case .stillOpen, .stillOpenAsTheLookFailed, .stillOpenAsAFileIsDamaged,
      .stillOpenAsCallsRun:
      break
    // `end` could ask nothing any more
    case .takesNoCallsAndKeepsItsFilesOpen(let why): await endByTheOpenFiles(why, into: folders)
    }
  }

  func timeLeft() -> Duration {
    timeForTheReads(
      from: .now, before: theKill, copyLasts: copyLasts, busyTimeout: db.busyTimeout)
  }
  // a turn has a quarter, and the last call of it can wait for a lock of another program
  let (statements, message) = await rows(timeLeft() / 4 - db.busyTimeout)
  await tellAPerson((toTell + [message]).joined(separator: "; "))
  await end(db, remembering: check, rows: statements, within: timeLeft(), into: folders)
}

/// The way out where `db.close()` met `why` only as the connections closed: no read is answered any more, and what is left is in the
/// files that the connection that writes has open. What was deleted of them is gone with the program, so it is taken out first, and
/// where one was moved to, only the program can say.
/// `folders`: those of `end`.
func endByTheOpenFiles(_ why: SQLiteReasonToKeepTheLog, into folders: [String]) async -> Never {
  let name = "ended-\(UUID().uuidString)"
  // before all else, as in `end`
  let unmarked = folders.filter {
    !FileManager.default.createFile(
      atPath: "\($0)/do-not-open-\(name)", contents: Data("\(name)\n".utf8))
  }
  await tellAPerson(
    "As this program closed its database it met this: \(why). Let nothing open the database: take the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database"
      + (unmarked.isEmpty
        ? ""
        : ". The file do-not-open-\(name) could not be written into \(unmarked): see that nothing starts this program")
  )
  for folder in folders {
    do {
      let (taken, others) = try takeOutTheDeletedFiles(into: folder, as: name)
      func listed(_ files: [String]) -> String {
        files.isEmpty ? "none" : files.joined(separator: "; ")
      }
      await tellAPerson(
        "What is left of its rows is in the files named here, all of them together. Deleted, and copied into \(folder)/\(name): \(listed(taken)). Not deleted, and not copied, each with the path where it is now, which can be another than it had: \(listed(others)). This program ends now, so there is nothing to stop, to compare or to continue. To see whether the last rows are there, begin at the words \"Then see that the last rows are in what you took out\" in step 5 of https://github.com/at-least/one-sqlite#take-a-deleted-file-out-of-a-program-on-linux"
      )
      exit(75)
    } catch {
      await tellAPerson(
        "Not every deleted file is known to be saved in \(folder). A folder incomplete-\(name) there is not whole: a file in it can be cut, and another be missing. A folder \(name) there has them all, but a power cut can still undo it. The reason: \(error)"
      )
    }
  }
  // its end would be the end of what was deleted, so a person or a SIGKILL ends it, and not the program itself
  await tellAPerson(
    "This program, the process \(getpid()), stays, as it can be the last to have the files. Do not end it before they are taken out: https://github.com/at-least/one-sqlite#take-a-deleted-file-out-of-a-program-on-linux"
  )
  // nothing resumes it
  unsafe await withUnsafeContinuation { (_: UnsafeContinuation<Never, Never>) in }
}

/// Copies each file that was deleted and that this program has open into the new folder `name` in `folder`, which is called
/// `incomplete-` and that name until every copy in it is whole. Returns their names there with the paths that they had, and the paths
/// of the files that were not deleted and that it has open to read and to write. For a program whose database takes no call any
/// more. Linux alone tells which they are: elsewhere it throws.
func takeOutTheDeletedFiles(
  into folder: String, as name: String
) throws -> (taken: [String], others: [String]) {
  let (links, deleted) = ("/proc/self/fd", " (deleted)")
  let numbers = try FileManager.default.contentsOfDirectory(atPath: links).compactMap {
    Int32($0)
  }
  let part = "\(folder)/incomplete-\(name)"
  try FileManager.default.createDirectory(atPath: part, withIntermediateDirectories: false)
  var (taken, others): ([String], [String]) = ([], [])
  var (names, files): (Set<String>, Set<String>) = ([], [])
  // by the numbers of their descriptors, an order that says nothing of the rows: this program writes nothing once the database takes no
  // call, and each copy is whole
  for number in numbers.sorted() {
    guard
      let link = try? FileManager.default.destinationOfSymbolicLink(
        atPath: "\(links)/\(number)"), link.hasPrefix("/")
    else { continue }
    let isDeleted = link.hasSuffix(deleted)
    let path = isDeleted ? String(link.dropLast(deleted.count)) : link
    // SQLite makes the `-shm` file anew from the log, and has its files open to read and to write, some of them more than once.
    // What is open to write alone, as a log of the program's own, gives no byte
    var its = stat()
    guard !path.hasSuffix("-shm"), fcntl(number, F_GETFL) & O_ACCMODE == O_RDWR,
      unsafe fstat(number, &its) == 0, its.st_mode & S_IFMT == S_IFREG,
      files.insert("\(its.st_dev) \(its.st_ino)").inserted
    else { continue }
    guard isDeleted else {
      others.append(path)
      continue
    }
    var copy = URL(filePath: path).lastPathComponent
    if !names.insert(copy).inserted { copy += "-of-descriptor-\(number)" }
    // by the open file itself, which is not closed: a file that is opened anew and closed takes this process's locks along
    let from = FileHandle(fileDescriptor: number, closeOnDealloc: false)
    try from.seek(toOffset: 0)
    try Data().write(to: URL(filePath: "\(part)/\(copy)"), options: .withoutOverwriting)
    let to = try FileHandle(forWritingTo: URL(filePath: "\(part)/\(copy)"))
    defer { try? to.close() }
    while let piece = try from.read(upToCount: 1 << 20), !piece.isEmpty {
      try to.write(contentsOf: piece)
    }
    try to.synchronize()
    taken.append("\(copy), which was at \(path)")
  }
  // the names of the files in the folder and its own are kept by the folders, which a power cut can undo until they are synced
  func sync(_ folder: String) throws {
    let number = unsafe open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard number >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { close(number) }
    // a file system that syncs no folder answers with one of the two
    guard fsync(number) == 0 || errno == EINVAL || errno == ENOTSUP else {
      throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
  }
  try sync(part)
  try FileManager.default.moveItem(atPath: part, toPath: "\(folder)/\(name)")
  try sync(folder)
  return (taken, others)
}

/// The `within` of `end`: ten seconds are for its messages, and ten for `askEachReader`. Zero or less where nothing is left,
/// and `end` then reads no row and writes only a copy.
func timeForTheReads(
  from now: ContinuousClock.Instant, before theKill: ContinuousClock.Instant,
  copyLasts: Duration,
  busyTimeout: Duration
) -> Duration {
  now.duration(to: theKill) - copyLasts - busyTimeout - .seconds(20)
}
```

- **Have the program catch SIGTERM from its start on**, with `signal(SIGTERM, SIG_IGN)` and a
  `DispatchSource.makeSignalSource`, whose handler in a `main.swift` is written `{ @Sendable in … }`: without that word it
  belongs to the main actor, and ends the program by a trap. A signal that is not caught ends the program at once, and it
  gives nothing: catch each other one that can come so too, as SIGINT by Ctrl-C and SIGHUP by a terminal that closes. Give
  `signal(SIGPIPE, SIG_IGN)` there too: else a message that is written to a pipe or a socket whose reader has gone ends the
  program before it has given a row. A task apart from the work calls the function.
- A SIGKILL follows the SIGTERM, which no program can catch: systemd sends it after the unit's `TimeoutStopSec=`, by the
  manual systemd.service(5), and `systemctl show -p TimeoutStopUSec <unit>` prints how long that is. Set that time before it
  is needed, by the sum below, and give the program the same number as a setting, as nothing tells it. `theKill` is the
  moment of the SIGTERM and that time after it. Nothing kills a program that was told to quit: for it `theKill` is the moment
  of the command and the same time after it.
- **`.closed` does not show that no file was written over by `cp`**, for which the function asks before it: where no read or
  write has failed by that, the close writes the log into that file, and rows that the memory alone had are gone. A read can
  give the older rows of that file with no error, or the newer ones out of the memory of its reader, also as the answer of a
  check. So the function opens the path a second time for its questions. While the file at the path is the one that `db` has
  open, that open, the questions and the close after them write nothing into the file, the log or the `-shm` file, and take no
  lock away from the first: SQLite keeps one list of locks for a file and a process, and no program can end the log while the
  first has it open. Do not read the file by anything else in this process, as by `FileHandle` or `Data(contentsOf:)`: the
  system takes every lock on a file from a process that closes it once.
- **Where another file was moved to the path and the log or the `-shm` file of `db` is still beside it, or where the log of
  `db` was deleted, the second open is refused**, by `SQLiteError.filesAreLost` with the step `.open`, or by the code 522 where
  the deleted log had rows. No file that has rows is changed, and an empty log can be left in place of the deleted one: `end`
  gives the rows then. The function's own looks are there for what that does not hold:
  - By the one right before it, after all that it waits for, it opens nothing where a file is lost already. With the log and
    the `-shm` file moved away too the open of another file goes through. It takes no row of `db`, but it can put that file into
    WAL, and its close copies the log of that file into it.
  - By the one right after it, it asks nothing where a file was lost in between, as the answers can be those of another file. It
    closes the second database then. Where that has the file of `db`, its close copies and deletes nothing, as `db` has the
    file open still. Where it has another, it has no file of `db`.
- Where the message after the close names a full-text index, the program writes that one anew at its next start: it learns of
  it there by a person, or by the same check. Step 5 of "A file that was replaced during the open" below says how, and what
  is done about a row that breaks a rule of its table.
- **Where `db.close()` returns `.takesNoCallsAndKeepsItsFilesOpen`, no call can give a row any more**, and `end` is not
  called: `endByTheOpenFiles` takes its place. A file was lost, or damage was met, in the moment between the look of the close
  and the end of its connections. Nothing was copied or deleted by that, so each row that was written is in the file and the
  log, and what was deleted of them the function copies out of the program, on Linux, before it ends. **A file that was moved
  away is not copied, and can be the log that has the last rows**: the message names each file that was copied, with the path
  that it had, and each that was not deleted, with the path where it is now, and what is left of the rows is in all of them
  together. Whoever takes the steps below counts what it took out as a file or a log that was taken out by "Take a deleted
  file out of a program on Linux", and begins in step 5 there at the words "Then see that the last rows are in what you took
  out": the program has ended, so there is nothing to stop, to compare or to continue. The folder of the copies is called
  `incomplete-ended-…` until each of them is whole and on the disk. One that is called so still can lack a file, or have one
  that is cut: keep it until the owner of the data has seen the last rows elsewhere, as it can be all that there is.
  Where another program has the same deleted files open and writes into them meanwhile, the copies may not fit each other:
  take them out of that one again, as it is said there, while it is stopped. Where nothing could be taken out, as on macOS or
  on full disks, the program does not end by itself.
- `end` writes a copy also where one failed, and another where there is one, as another program can have written since: a
  copy costs at most the rows in the memory of the one reader that writes it, and the end costs those of every connection.
  **It reads the rows first where the copy can lack some**, as no error says so, for a set time, so that the copy has its
  turn:
  - *A call or a check met a damaged file, or the database's own file was `.emptied`.* A file that was written over can give
    a copy that lacks rows which the reads gave.
  - *Another file is at the path of the database's own, or was.* A program that opened it can have met the log beside it,
    have written the log into that other file, and have marked it as written. From then on this program takes those rows from
    its own file, which never got them.
  - *The log or the `-shm` file was lost, or another was in its place, while the file was at its path, also where the file is
    gone from there since.* A program that opened the path meanwhile can have changed or deleted rows in the file, which this
    program still has in its memory.
  - *The `-shm` file is lost and the log is not, also where the file is gone from its path.* By another `-shm` file a program
    can have written over rows in the log.

  In the one case left, where nothing is at the path of the database's own file any more, the copy comes first, and the rows
  are read only where it fails.
- It ends by `exit`, and does not call `db.vacuum()`. A return before that from the function that holds the database costs
  the rows that its memory alone has, and the copy. Its files stay open, as "Use" above says, and "Take a deleted file out of
  a program on Linux" below gets them back. By `exit` the file and the log at the path stay byte for byte as they were. A
  file or a log that was deleted is gone with the end of the last program that has it open, and what the program gave is then
  all there is of it. `exit` waits for a thread that is inside `readLine()`, on Linux for as long as no line comes, and the
  program then neither ends nor gives up its database. `FileHandle.standardInput.availableData` holds up no `exit`.

`stopWork()` is the program's own, and returns once every write, every read and every copy has ended:

- From its call on no work is begun, also none that a command asks for. It opens none of a person's five ways above
  again: the program does, after a loss once `saveIfAFileIsLost` has returned true, and never from the SIGTERM or the
  command to quit on, which the program notes before it calls `stopTheWorkAndEnd`. `db.close()` refuses each call made
  while it waits.
- It cancels the tasks of the writes and reads that still wait, and awaits them: left to themselves the writes wait the whole
  `busyTimeout` for a lock of another program, one after the other, and the SIGKILL can come before `end` has begun. To
  cancel stops no read whose body has begun, and no copy that a reader has: it awaits their tasks to the end.
- It calls `db.pagesWritten()` last, from a task that is not cancelled. The task of a write that is cancelled
  ends before the write has let go of its wait for a lock, about a tenth of a second later, or some ten seconds where SQLite
  makes its own tries for the log's index, as where another program was stopped in the middle of a commit. That call returns
  once every write called before it has ended, one that threw or was cancelled too. It waits for no read.
- **None of the tasks that it cancels calls it**, also not the one whose read or write threw for a loss or for damage:
  it would wait for its own end. That one ends as after any other error, and the task that calls `saveIfAFileIsLost`
  stops the work.
- It can be called again while a call of it is under way, by that task and at the SIGTERM: each returns once the work has
  ended.

The task that calls `saveIfAFileIsLost` is cancelled first of all, as its copy would else begin once the reads have ended,
and the stop time below counts the longer of the two alone. Cancelled before its copy has begun it writes none, and says so
to the person: the one of `end` stands in its place.

- `remembering` is the `check` of the database that `saveIfAFileIsLost` was given. What the looks found `end` asks of
  `db.lossMet`, as a later look can miss what an earlier one found. What came and went between two looks no answer may
  tell: another file at the path, or the program's own, or the log gone first and the file before the next look. And
  none ever tells that a program opened the file under a new name and changed it there. `saveIfAFileIsLost` then writes
  a copy, and `end` takes the copy alone for enough, and it can lack rows. The steps below have the person ask about
  that.
- `highestKeys` and `rows` go by what the program notes while it runs: the highest key of each table (the highest
  `"rowid"`, where the key is a text), right before each backup is begun, and again each time it asks `db.lostFiles()`,
  as the question can fail later. **Once its work has stopped it notes no more**, also where it goes on calling
  `db.lostFiles()` each second: it writes no row after that, and a read can take the place of rows that the memory alone
  has. The number is one of a write that has committed, as after a rollback a sound database would count as damaged by
  it at the end. **It keeps the highest number that it ever noted for a table, and never puts a lower one in its
  place**: once the file was written over in its place, or another was at the path between two looks, the question can
  give the highest key of an older state, with no error. A program that has these numbers in its memory alone no longer
  knows at its next start what the last backup lacks: it makes one then, or, where that takes too long, counts as one
  that has no backup, for which the first kind of `rows` below says what to give.
- `rows` makes the statement of step 3 of "Have a running program give its rows" below for each key of its step 4, each
  written on one line, in this order:
  1. *The keys that the last backup lacks*, which are those above the number that was noted right before it, of all tables,
     those of the table with the fewest rows before the others, and in each from the highest down. It begins past the highest
     one noted by as many keys as can be written between two notes, and no more, as each takes time too: the most rows that
     the program adds there in that time, an import counted in, and twice that for room, as a note can come late. For one
     that adds up to 50 rows in a second and notes each second that is 100. A number between that no row has is given too, as
     the program cannot tell. **Where there is no backup, every key is one that it lacks**: give those of the last days here,
     or as many as you choose, and the older ones as the last.
  2. *The rows that were changed since the backup*, where the program notes their keys as it writes. Without that a changed
     row that is not reached is lost, though the backup has its older one.
  3. *All others*, but no more than `eachTurn` lasts for, as all these statements are in the program's memory at once. One
     busy machine read some 2,000 for each second: take the number that you read by trying it. The first two are given whole
     however short the time is.

  A full-text index whose texts a table has too is left out, with the tables that it makes for itself: it is written anew.
- The `message` of `rows` says which keys were left out, as no file names them, and the highest key that was noted of each
  table, as a key above that may never have been written. It also says which keys `rows` has, in their order, as "t 900 to
  500, then notes 80 to 1": where the time is over first, `-writer.sql` has only the first statement that was not asked, and
  the number of all that were not. The readers are asked in another order. The keys that are missing in the end are those of
  `rows` that no file has an `INSERT` for. Those that `-readers.sql` alone has an `INSERT` for are in doubt too: it can be an
  older row.
- `copyLasts` is the longest that a copy took, written to the disk of the folder. The program measures each that it makes,
  its backups too, and takes as many times more as the database has more rows since. Before the first it is what a trial
  gave. Where the folder of the first copy fails, as by a full disk, the next one gets its turn from what is left.
- `within`, the time for the reads, has once the `busyTimeout` taken off, as it is looked at before each read, and the last
  one by the connection that writes can begin right before it is over and wait that long for a lock of another program. No
  other read waits for a lock past `within`. The copy that `end` writes can, where a program reads the log anew after another
  one was killed: no time is set aside for that. Where another program holds its lock all the while, what the connection that
  writes alone has in its memory is not read, and the readers have a turn for sure only where `within` is more than four
  times the `busyTimeout`.
- **The stop time of the unit is the sum of these**, in seconds, each as long as it can last:
  - What the two questions before `db.close()` take, of which the check reads the whole file, and reads it a second time where
    it gives a line that is excused, so try it so, and twice the `busyTimeout` more: the second database can wait for the lock
    of a program that reads the log anew after another one was killed, and the open of an older copy that is not in WAL waits
    the whole of it before it is refused. Meanwhile the program has ten files more open.
  - What `stopWork()` waits for. The connection that writes and the readers work side by side, so **take the longer of these
    two, and not both**:
    - *The connection that writes*: the longest of the calls that the program makes there. A `vacuum()` counts as long as it
      lasts and once the `busyTimeout` more, and an `emptyWriteAheadLog()` so and twice the `busyTimeout` more, as each waits
      for a lock to its end, also where it is cancelled.
    - *The readers*: the longest of the calls that the program makes there, a `read` with a `within:` as long as that. A
      `writeCopy(to:)`, for a backup or by `saveIfAFileIsLost`, counts as long as a copy lasts and five times the
      `busyTimeout` more: it begins up to five reads one after the other, and each can wait for a lock as the two questions
      can.
  - Ten, for the tries of SQLite's own that a cancelled call can be in.
  - What `db.close()` takes, but only where that is longer than all the points below together, and then in their place:
    once it has begun to copy, nothing comes after it. It copies the log into the file, which lasts the longer the more
    pages the log has. The log grows with a large write, and for as long as a read lasts, as it begins anew only once no
    read uses it. Look how large the `-wal` file ever gets, write as much in a trial, and take the time of `db.close()`
    there, on the disk of the database. A program that calls `db.emptyWriteAheadLog()` as the last of `stopWork()` has
    that time in that call, and counts it there.
  - Two, for the message right before `end`.
  - `within`: four times the `busyTimeout`, and four times what it takes to read the first two kinds of `rows` and as many of
    the third as you want, as a turn can be as short as a quarter of it less one `busyTimeout`.
  - Once the `busyTimeout`, for the last read, which can wait past `within`.
  - What a copy lasts, for the one that `end` writes.
  - Twenty: ten for `askEachReader`, which asks for so long where a reader cannot begin, and two for each of five messages of
    `end`.

  With a `busyTimeout` of 10, two questions that take 4, no `vacuum()` and no `emptyWriteAheadLog()`, a copy of 5 and those
  `rows` read in 1, that is 170 seconds: 4 + 20, 5 + 50, 10, 2, 40 + 4, 10, 5 and 20. A shorter `busyTimeout` needs less.
- `into` has two folders at least, on two disks, each there and writable: where one fails, the next is taken. Give a folder
  that was made inside the disk, and never the one that the disk is mounted at: that one is there, and empty, also while the
  disk is not mounted, and a start would then find no mark in it. **Where none can be written nothing is saved**, so the
  program asks `mayOpenTheDatabase` below before it opens the database.
- `tellAPerson` returns within a second or two here, also where the network is gone, as a machine that shuts down can have
  ended it: what waits for it is the rows. A write that fails there is passed over, as by `try? file.write(contentsOf: data)`:
  `FileHandle.write(_:)`, without the label `contentsOf:`, ends the program where it fails.

```swift
import Foundation
import OneSQLite
import Synchronization

/// The one way out of a program that lost a file, or met a damaged one, and that has to end all the same: before `db` is let
/// go, by which the rows that its memory alone has are gone. `rows`: statements that give one row each as a statement that
/// writes it again, the keys that no backup has first. `time`: what the reads may take before the copy has its turn, but for one
/// call that waits for a lock of another program. `folders`: of this database alone, on other disks than the database's, the next
/// for where one cannot be written.
func end(
  _ db: SQLiteDatabase, remembering check: DamageThatACheckFound, rows: [String],
  within time: Duration, into folders: [String]
) async -> Never {
  let name = "ended-\(UUID().uuidString)"
  let left = Mutex(folders)
  struct NoFolderIsLeft: Error {}
  @Sendable func inOneLine(_ words: String) -> String {
    words.split(whereSeparator: \.isNewline).joined(separator: " ")
  }
  @Sendable func add(_ lines: [String], of statement: String, to end: String) throws {
    let text = (["-- \(inOneLine(statement))"] + lines).joined(separator: "\n") + "\n"
    while let folder = left.withLock({ $0.first }) {
      do {
        let path = "\(folder)/\(name)\(end)"
        if !FileManager.default.fileExists(atPath: path) {
          try Data().write(to: URL(filePath: path), options: .withoutOverwriting)
        }
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        defer { try? file.close() }
        try file.seekToEnd()
        return try file.write(contentsOf: Data(text.utf8))
      } catch {
        // a folder that is gone or a disk that is full: this answer and all after it go into the next
        let isLast = left.withLock {
          $0.removeFirst()
          return $0.isEmpty
        }
        if isLast { throw error }
      }
    }
    throw NoFolderIsLeft()
  }
  /// By the connection that writes. A read that failed is a line that begins with `--`.
  @Sendable func givenByTheWriter(_ statement: String) async -> [String] {
    do {
      return try await db.readToRescueRowsByTheWriter { tx in
        try tx.values(SQL(trusted: statement)) as [String]
      }
    } catch { return ["-- the writer failed: \(inOneLine("\(error)"))"] }
  }
  /// Whether a row of the answer stood in one page, whatever its table. Of a longer one a part stands in pages of its own, which
  /// SQLite can have read in the file, where they are gone or another's.
  @Sendable func isSurelyWhole(_ answer: [String], inPagesOf pageSize: Int) -> Bool {
    // the bytes that a row has in one page at the most, by SQLite's file format, where its table is WITHOUT ROWID; and half of
    // that, as a number can take more bytes than its digits
    let most = ((pageSize - 12) * 64 / 255 - 23) / 2
    return answer.contains { $0.hasPrefix("INSERT") && $0.utf8.count <= most }
  }
  @Sendable func notAsked(_ count: Int, as why: String = "the time was over") -> [String] {
    ["-- \(why): the last \(count) statements were not asked here"]
  }
  @Sendable func giveRows() async throws {
    let start = ContinuousClock.now
    // the smallest that there is, for where the writer does not say it
    var pageSize = 512
    for statement in [
      "SELECT 'PRAGMA page_size = ' || \"page_size\" || ';' FROM pragma_page_size",
      "SELECT 'PRAGMA encoding = ''' || \"encoding\" || ''';' FROM pragma_encoding",
      "SELECT \"sql\" || ';' FROM sqlite_schema WHERE \"sql\" IS NOT NULL",
      "SELECT 'PRAGMA user_version = ' || \"user_version\" || ';' FROM pragma_user_version",
    ] {
      if .now >= start + time / 2 {
        try add(notAsked(1), of: statement, to: "-definitions.sql")
        continue
      }
      let answer = await givenByTheWriter(statement)
      try add(answer, of: statement, to: "-definitions.sql")
      if let words = answer.first, words.hasPrefix("PRAGMA page_size = ") {
        pageSize = Int(words.dropFirst("PRAGMA page_size = ".count).dropLast()) ?? pageSize
      }
    }
    // each statement by its place in `rows`: two of them are equal as Strings where they differ by the spelling of an accent alone
    var (missing, given): ([Int], [Int]) = ([], [])
    var (isGivenByTheWriter, isNoRowToTheWriter): (Set<Int>, Set<Int>) = ([], [])
    for (place, row) in rows.enumerated() {
      // a quarter is then left for the readers, and one for the last reads
      if .now >= start + time / 2 {
        try add(notAsked(rows.count - place), of: row, to: "-writer.sql")
        missing += place..<rows.count
        break
      }
      let answer = await givenByTheWriter(row)
      try add(answer, of: row, to: "-writer.sql")
      if isSurelyWhole(answer, inPagesOf: pageSize) {
        given.append(place)
      } else {
        missing.append(place)
        if answer.isEmpty { isNoRowToTheWriter.insert(place) }
        if answer.contains(where: { $0.hasPrefix("INSERT") }) {
          isGivenByTheWriter.insert(place)
        }
      }
    }
    // those that the writer lacks first: what a reader reads takes the place of other rows in its memory
    var (toAsk, isGivenByAReader) = (missing + given, Set<Int>())
    rounds: for _ in 1...10 where !toAsk.isEmpty {
      var again: [Int] = []
      for (asked, place) in toAsk.enumerated() {
        let row = rows[place]
        if .now >= start + time * 3 / 4 {
          try add(notAsked(toAsk.count - asked), of: row, to: "-readers.sql")
          break rounds
        }
        let answer = await askEachReader(of: db, row)
        try add(answer, of: row, to: "-readers.sql")
        if isSurelyWhole(answer, inPagesOf: pageSize) { isGivenByAReader.insert(place) }
        if answer.contains(where: { $0.hasPrefix("-- not all readers") }) {
          again.append(place)
        }
      }
      toAsk = again
    }
    // step 7 of "Have a running program give its rows": no read of the writer may come after it. What a reader gave takes no row
    // off, as it can be the older one of a file that was copied over this one, while the writer has the newer one in its memory.
    // First those that the writer gave, as a read that failed can end the transaction, and no other can begin where the first page
    // is gone; then those whose read failed or was not begun. In each of these two parts first what no reader gave whole. And at
    // the end those that are no row to the writer, as it says so again
    var last = (0...4).flatMap { turn in
      missing.filter {
        let part = isGivenByTheWriter.contains($0) ? 0 : 2
        return turn
          == (isNoRowToTheWriter.contains($0)
            ? 4 : part + (isGivenByAReader.contains($0) ? 1 : 0))
      }
    }[...]
    while let next = last.first {
      // not begun then, as its begin can wait for a lock
      if .now >= start + time {
        return try add(notAsked(last.count), of: rows[next], to: "-last.sql")
      }
      do {
        // gives how many statements were asked in this transaction, of which nothing is kept
        let asked = try await db.readToRescueRowsByTheWriter { [last] tx in
          try tx.execute("PRAGMA user_version = 0")
          for (asked, place) in last.enumerated() {
            if .now >= start + time { return asked }
            let answer: [String]
            do {
              answer = try tx.values(SQL(trusted: rows[place]))
            } catch SQLiteError.rolledBack where asked > 0 {
              // by the error of the read before this one SQLite ended the transaction. This statement was not asked: a new
              // transaction asks it
              return asked
            } catch {
              answer = ["-- the writer failed: \(inOneLine("\(error)"))"]
            }
            try add(answer, of: rows[place], to: "-last.sql")
          }
          return last.count
        }
        last = last.dropFirst(asked)
      } catch {
        // its own error, that no folder is left, would hide this one
        try? add(
          ["-- the writer failed: \(inOneLine("\(error)"))"]
            + notAsked(last.count, as: "no transaction could begin"),
          of: rows[next], to: "-last.sql")
        throw error
      }
    }
  }
  @Sendable func writeACopy() async -> Bool {
    for folder in folders {
      let copy = "\(folder)/\(name).db"
      do {
        try await db.writeCopy(to: copy)
        await tellAPerson("A copy is at \(copy).")
        return true
      } catch { await tellAPerson("No copy to count on was written: \(error)") }
    }
    return false
  }

  // before all else, as the end can come at any moment: the program looks for it before each open
  let unmarked = folders.filter {
    !FileManager.default.createFile(
      atPath: "\($0)/do-not-open-\(name)", contents: Data("\(name)\n".utf8))
  }
  await tellAPerson(
    "This program was told to end after its database's files were lost or damaged. What it still has goes to files that begin with \(name) in \(folders). Let nothing open the database: take the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database"
      + (unmarked.isEmpty
        ? ""
        : ". The file do-not-open-\(name) could not be written into \(unmarked): see that nothing starts this program")
  )
  var isAnswered = false
  do {
    _ = try await db.lostFiles()
    isAnswered = true
  } catch {
    await tellAPerson(
      "Which files are lost could not be asked, so the rows are read before a copy is written: \(error)"
    )
  }
  let (line, met) = (await check.line, db.lossMet)
  let damage = db.damageMet.map { "\($0)" } ?? line
  // the person chooses the steps by all that was seen, and may have been told of the first loss alone
  if damage != nil || met != nil {
    let words = [damage, met.map { "\($0)" }].compactMap { $0 }.joined(separator: ", and ")
    await tellAPerson("Until its end it has seen this: \(words)")
  }
  // where no loss is known either, nothing says that a copy has every row
  let hasTheCopyAll =
    isAnswered && damage == nil && met.map { !$0.aCopyCanLackRows } ?? false
  if hasTheCopyAll, await writeACopy() { exit(75) }
  do {
    try await giveRows()
    await tellAPerson(
      "The rows that it still gave, if any, are in the files that begin with \(name).")
  } catch { await tellAPerson("Not all rows were given: \(error)") }
  if !hasTheCopyAll { _ = await writeACopy() }
  exit(75)
}
```

What it writes begins with one name, `ended-` and a number of its own, and can be in more than one of the folders. The name
is also the end of the name of the file `do-not-open-ended-…`, which it leaves in each folder first, so two programs of one
database each leave a file of their own. A copy ends in `.db`, and the answers of the reads are in `-definitions.sql`,
`-writer.sql`, `-readers.sql` and `-last.sql`. The rows are in the files as they are given, so a SIGKILL costs those that
were not asked for yet, and a copy that was not finished. Where the time was over first, a line that begins with `-- the
time was over` says how many statements were not asked, and in `-last.sql` one that begins with `-- no transaction could
begin` does so where that was the reason. The statement that stands above either line is the first of them. `-last.sql` has
another order than `rows`: a statement that no line of it names was not asked there, or did not have to be, as `-writer.sql`
has its whole row. **A copy is finished only where the program told of it**: one that the SIGKILL met is a part, and may
open all the same.

**Keep the program from being started again on what is at the path**, as a supervisor does, and a machine at its next start:

- The program asks `mayOpenTheDatabase` before each open of the database, with the folders that `end` is given. Where the
  answer is false it opens nothing and ends with the status 75. The answer is false where a file whose name begins with
  `do-not-open` is in one of the folders; where one of the folders is not there, as its disk is not mounted, since such a file
  can be in it; and where none can be written, as an end before can have been unable to leave its file then. The program never
  deletes such a file: a person does, in the steps below.
- Tell the supervisor not to start it again after that status. In a unit of systemd that is `RestartPreventExitStatus=75`, by
  its manual, systemd.service(5): no unit was run for this text, so try it with yours. Any other that starts it all the same,
  or the next start of the machine, meets the file.

```swift
import Foundation
import OneSQLite

/// Asked before each open of the database, with the folders that `end` is given: whether the program may open it. Where it may
/// not, a person was told why, and the program ends with the status 75.
func mayOpenTheDatabase(whoseEndWritesInto folders: [String]) async -> Bool {
  for folder in folders {
    do {
      let names = try FileManager.default.contentsOfDirectory(atPath: folder)
      if let mark = names.first(where: { $0.hasPrefix("do-not-open") }) {
        await tellAPerson(
          "\(folder)/\(mark) is there: a program was told to end after its database's files were lost or damaged. Nothing is opened: take the steps of https://github.com/at-least/one-sqlite#watch-the-files-of-an-open-database"
        )
        return false
      }
    } catch {
      await tellAPerson(
        "\(folder) cannot be looked at, and a file do-not-open can be in it. Nothing is opened. See that its disk is there: \(error)"
      )
      return false
    }
  }
  var canOneBeWritten = false
  for folder in folders {
    let trial = URL(filePath: "\(folder)/written-at-a-start-\(UUID().uuidString)")
    do {
      try Data("written".utf8).write(to: trial, options: .withoutOverwriting)
      try FileManager.default.removeItem(at: trial)
      canOneBeWritten = true
    } catch {
      await tellAPerson("\(folder) cannot be written, and could save nothing: \(error)")
    }
  }
  // an end before can have been unable to leave its mark
  if !canOneBeWritten { await tellAPerson("Nothing is opened, as no folder can be written.") }
  return canOneBeWritten
}
```

Each write looks for lost files as its body ends, before its commit, so a program that confirms its writes to others, as
a server does, confirms none that a loss before that look concerns, and needs no line for it. **A body asks by itself, with
`tx.lostFiles()` and then `db.lossMet` and `db.damageMet`, before it does something that no rollback takes back**, as
where it writes a file: what is found later rolls the rows back, and not the file. `tx.lostFiles()` alone does not tell
it: a file that another call found lost can be back at its path by then, and the write is refused all the same.

```swift
import Foundation
import OneSQLite

struct FilesAreLostOrDamaged: Error {}

/// Called in a body right before it does something that no rollback takes back. It throws where a file of the database is lost, was
/// lost before, though it is back by now, or was found damaged: nothing that the body wrote is kept then.
func throwIfAFileIsLostOrDamaged(of db: SQLiteDatabase, askedBy tx: SQLiteReadTx) throws {
  // the look first, as `db.lossMet` has by then what it finds, beside what any other call found
  _ = try tx.lostFiles()
  if db.lossMet != nil || db.damageMet != nil { throw FilesAreLostOrDamaged() }
}

try await db.write { tx in
  try tx.execute("UPDATE \"stories\" SET \"name\" = \(name) WHERE \"id\" = \(id)")
  try throwIfAFileIsLostOrDamaged(of: db, askedBy: tx)
  try Data(name.utf8).write(to: page, options: .atomic)
}
```

The caller gets `SQLiteError.filesAreLost` for a loss, or the error of the damage, and not the one that the body threw.
Nothing has to be noted: `db.lossMet` has the loss from then on, also where the next look no longer shows it, and
`saveIfAFileIsLost` above goes by that at its next call.

The program goes on asking `db.lostFiles()` each second beside that: a file can be lost right after the look, and while
nothing is read or written.

These steps are for the person who is told. They are also for one who finds that a program says "malformed", "not a
database" or a disk I/O error of the code 522, as it runs or as it opens the database, or that something emptied, cut or
wrote over the file or the log of a database in use, though no program said a word. `L`, `F` and the three rules are those
of "A log without its database" below.

**A program that told of a loss remembers it until a person says that nothing was lost**, also once every file is at its
path again: it does no work, its close leaves the file and the log as they are, and it goes on telling. Say so to it
only where a step here says that nothing was lost, and has you do it. That every file is there again is no such step,
nor is a message that says "then no file was lost any more": **a program that is told so wrongly costs rows**, as it
writes its log into a file, or over another program's log, which can have changed meanwhile.

**Before a step here has you say that nothing was lost, read what each program has told, up to its end.** After "What was
lost:" a message has all that the program has seen since it opened the database, the oldest first, with ", then" before
each thing that came later. A step judges one loss alone, and names the words that are its own. So:

- Go by the newest message that each program told before you put anything right, and by all that it has after "What was
  lost:". Write it down before you begin.
- **Where it has any words that are not among the step's own, something else was lost too, and the step is not so**: do not
  say that nothing was lost, to no program, also where nobody whom you ask knows of anything else, and where every file
  is there. The program has seen it. Go on where the step sends you in every other case, and do not come back to it
  because of a later message.
- "then no file was lost any more" is among no step's own words where a message had it before you put anything right. The
  files were back for a time then, without your doing, and another program can have written into them.
- "the system did not say whether" a file is lost is among no step's own words either. It is no answer that the file was
  unharmed: it can have been gone at that moment, or another one been there.
- What a program tells after you put things right begins with the same words, and can have more at its end. Each step says
  what comes there by your own doing. Where there is anything else, the step is not so any more.

How a program is told that nothing was lost, whoever wrote or runs it knows. Where its messages begin with "Loss" and a
number, give it the number of the newest one, once you have read that one to its end too.

**Where a program has ended by itself in the way above**, its messages and each file whose name begins with `do-not-open`
name what it gave, in each of its folders. Several programs of the database can have ended so, each with a file of its own:
what stands in such a file, and in its name after `do-not-open-`, is what the names of that program's files begin with. A
folder of that name, also with `incomplete-` before it, has files that the program took out as it ended: its message says
which, where the others are, and where to go on. Leave each file `do-not-open…` where it is until a step has you open the
database again, and move them all away then, out of each folder: the program opens nothing before. A program that told of a
copy, and whose messages do not say "This program was told to end", did not end so, but at once, as by `kill -9`. Count one
that has ended and told that no copy was written, or told nothing, the same way. For both, take no point that stands before
step 1 but the case "nothing is at" of all three, also not the one of a `.db` file with no `.sql` file: where that case does
not hold, go on to step 1, and count the copy as an answer. Where a message says that the file could not be written into a
folder, see first that it is in another one. Where it is in none, make one by hand in a folder where the program looks,
under a name that begins with `do-not-open`: it can hold anything, or nothing, as a program goes by the name alone. Take
step 1 here first, which finds the other programs that have the database open and keeps the rest out. Then go by the files
of each program that has ended so.

But **where each of its messages says "nothing is at" of all three, `F`, `L`, and `F` with `-shm` after it, and
`sudo ls -l` shows a file with bytes at `F`**, the program may only have been shut out of the folder, and its files be the
ones that are there: its end left them as they were. The step's own words are these, once, for the three together. Where a
message has any other after "What was lost:", this case is not so. No number shows it any more, but the rows do. Where step 1
has kept every other program out, and none has the database open:

- Copy `F`, with `L` where that is there, to a new folder, and make a second copy of that, and one of the copy that the
  program told of. The folder is shut to you too, so each copy is made with `sudo`, and then given to you by `sudo chown`.
- Open the second copy with `sqlite3`, and compare it with that of the program, by both statements of step 2 of "See whose a
  log is" below, with the program's in the place of `"alone"`. Where a statement gives a row or an error, or the program
  told of no copy, this is not so, and the file at `F` can be another or a damaged one: go by the points after these, or to
  step 1 for a program that ended at once. Before the database is opened again by them, give a folder that is shut back what
  it had all the same, as step 1 says.
- Where both end without an error, and neither gives a row, nothing was lost. Ask who runs the machine what the folder
  had, what changed it, and as whom the program runs, and see that it does not come again. Give the folder back what it
  had, as step 1 says. Move each file `do-not-open…` to a new folder, tell the owner of the data, keep the copies, and
  start the program, which knows nothing of the loss by then. You are done.

In every other case:

- *There is a `.db` file that the program told of, and no `.sql` file.* Of two, the one whose name begins with `ended-`
  is the newer. It is the copy of a program at whose path no file was as it ended, and which had seen neither another
  file there, nor its log or its `-shm` file lost before the file, nor its own file back at the path after a loss. Take
  step 2 for the other programs, with the ended one as one whose copy is there and that cannot be told anything, and go
  on as it says. In step 4 no program is left to end, and the owner and the permissions are those of a program's file or
  of the log, as the third rule says, also where all of these are gone.
- *There are `.sql` files.* They are the answers of steps 2 to 7 of "Have a running program give its rows" below. Where
  another program has the database open, have that one give its rows by those steps too, before it is ended. Then take step 8
  there, up to its database of the rows alone, and come back here with that before you go on to "Write copied rows into a
  backup". Leave out what it asks of the program that has ended: `-readers.sql` is what it calls the file of step 6, and
  `-last.sql` has the answers of step 7. A `.db` file that the program told of is one answer more, which can lack rows without
  a word. Rows that are still missing can be in the file and the log at the path, which the end left as they were, and where the
  file was moved away, in that one and the log beside it: look for it as step 4 of "A log without its database" says, also where
  you miss no row, as you may not know of one. "Read the
  rows out of a damaged file" below gives them out of a copy of the two, in the file with which it ends. Show the owner of the
  data each row there whose key no program gave, and each that has other values than a program gave under the same key. Show them
  too each row that a program gave and whose key that file lacks: it can have been deleted since, and the older file still have it.
  Write those that they want into the database of the rows alone, and take out of it those that they say were deleted, before
  you go on with it. The backup can have a deleted row too: delete each of these also from the copy of the backup that step 2
  of "Write copied rows into a backup" makes, once its rows are written. Then take steps 3 and 5 of "A log without its
  database", and in step 5 the point on a program that gave rows by reads, with the database of the rows alone and the backup of
  the owner: the file with which "Read the rows out of a damaged file" ended is not the one that goes to `F`.
- *There is neither*, or the program told of no copy and the `.sql` files have no `INSERT`: it had nothing more to give, or no
  time, or no folder that it could write, which its messages say. Take step 2 as for a program that has ended.

1. **Stop the work first, and end nothing.** Two programs that write on can write over each other's rows, so each second can
   lose more.
   - Have every program that uses this database stop its work, its reads too, also one that told nothing: the first read
     after a write lets go of the rows that its connection had in its memory. Hold one that has no way to be told so with
     `sudo kill -STOP <pid>`, and let it go on with `sudo kill -CONT <pid>` when a step below has it give its rows or ends
     it. Then look for more: `sudo lsof 'L'`, `sudo lsof +L1`, which lists the open files of every program that were
     deleted, and `sudo lsof -p <pid>` show which have the database open, the file at `F` or one that was there before.
   - **Where a message says "nothing is at" of all three, `F`, `L`, and `F` with `-shm` after it, look whether they are there,
     before you copy or move anything.** `sudo ls -l` with each of the three paths shows it, as root may search every folder.
     Where they are, run `sudo lsof 'F'`, `sudo lsof 'L'`, and `sudo lsof` with the path of the `-shm` file. Nothing was lost,
     and the program may only not search a folder any more, where all of this is so:
     - every program that told of a loss says "nothing is at" of the three, once, for the three together, **and has no
       other words after "What was lost:"**, as is said above these steps. These are this step's own words;
     - all three are there, `F` has bytes, and at least one program has the database open. Where none has, as the one that
       said so has ended, go back to what is said above these steps of a program that has ended, but where that has sent
       you here already: go on to the next point of this step, which begins with "Then keep every other program out", then;
     - each of the three commands names each program that has the database open: these are its own files;
     - no program says "malformed", "not a database" or a disk I/O error of the code 522, and whoever runs the programs
       and the machine says, once you have asked, that nothing emptied, cut or wrote over one of the three, as `cp`
       does, and that none of them was moved away and put back.

     Where one of these is not so, go on to the next point of this step, which begins with "Then keep every other program
     out". Where all are, do this:
     - `ps -o user= -p <pid>` names the user as whom the program runs. `sudo -u <user> test -x '<folder>' && echo yes`, given
       for the folder of `F` and for each one above it, prints `yes` for those that the user may search.
       `sudo ls -ld '<folder>'` shows the owner and the permissions of the one for which it prints nothing. Where it prints
       `yes` for each, ask who runs the machine what else can shut a folder to this program alone.
     - Have who runs the machine say what the folder had, and what changed it, and see that it does not come again. Give the
       folder that back, with `sudo chown` or `sudo chmod`. Once the line prints `yes` for each folder, give the three
       `sudo lsof` once more, and go on only where they name the same programs still.
     - Read what each program that told of a loss tells now. By your own doing its words can end in "then no file was lost any
       more". Where it has anything else that is new, go on to the next point of this step, as above.
     - Let the programs work again: by `sudo kill -CONT <pid>` one that you held, and one that stopped its work without
       a loss by the way in which it is told to begin it. **To each that told of a loss, a held one too, say that
       nothing was lost**, as is said above these steps: it begins its work by that.
     - One that told of a loss and has no way to be told so you end by its own way, or by `sudo kill <pid>`, and through
       the supervisor where it has one, and start it again. It ends as one that lost its files, with rows or a copy and
       a file `do-not-open…`, and leaves the log beside the file: the two together have every row. So neither move nor
       delete the file or the log, copy nothing over them, and put none of what it gave at the path. Once it has ended,
       move each file `do-not-open…` to a new folder, and start it.
     - See that a program that runs on says nothing of a lost file any more, after it was told so. Tell the owner of the
       data that no row was lost, and why the program said so. Keep the copies that it wrote. You are done, and take no
       further step here.
   - Then keep every other program out, and copy the log: take step 1 of "A log without its database". Where no log is at `L`,
     leave out what it says of one.
   - Meanwhile find out what took the file or the log, such as a script, a deploy, a restore or a job that cleans up, and see
     that it does not do so again. Where nobody finds it, tell the owner of the data so before you open the database again, on
     whichever way below: it can come back.
   - The disk of the database can have gone away under the programs, or another one been mounted over it, and nothing took
     the files then. Take step 1 of "See that the disk of a database is there" below. Where it finds that this is so, take
     that section to its end, in place of the steps 2 to 5 here.
2. **Find out who has the rows.** Write down three numbers of each program that has the database open, those of its file, of
   its log and of its `-shm` file: `sudo lsof -p <pid>` has them under `NODE`, and the disk of each under `DEVICE`. Two disks
   can give one number to two files, so two are the same only where both are. That of a program is the one at the path only
   where `sudo lsof` with that path, as `sudo lsof 'F'`, names the program: it goes by both.

   **Where a message says "another file is at" a path, look with `ls -l` at that path whether a link is there now**: its line
   begins with `l`, and has after `->` where the link leads. SQLite has none of the three files open by a link, so somebody
   put it there while the program ran, as by `mv` and `ln -s`. `sudo lsof` follows a link: that it names the program for that
   path does not say that the program's file is at it. `T` is here what `readlink -f 'F'` prints.
   - *A link is at `F`, and `sudo lsof 'F'` names the program that said so*: the link leads to the very file of that program,
     which has the rows. But SQLite looks for the log beside the file itself. So a program that opens `F` or `T` now has its
     log at `T` with `-wal` after it, while the one from before writes into `L`: two logs for one file, by which the two write
     over each other's rows.
     - **Where nothing is at `T` with `-wal` or with `-shm` after it, whoever runs the programs says that none was started
       since the file was moved, and that nobody opened the file with `sqlite3`, and no program told of any other loss,
       nothing was lost.** This step's own words are "another file is at" `F`, and before it "nothing is at" `F`, as
       between the move and the link. Where a message has any other after "What was lost:", as is said above these steps,
       take the next point. Move the link to a new folder, and put the file back with `sudo mv 'T' 'F'`, with every
       program running as it was. `ls -l 'F'` shows a file then, and `sudo lsof 'F'` names the program still. A program
       that asks again finds no file lost. By your own doing its words can end in "nothing is at" `F`, as there was
       nothing for a moment, and in "then no file was lost any more". Where it has anything else that is new,
       do not say that nothing was lost, and go on with the cases that stand after these on links, as no link is at `F`
       any more. Otherwise say to each program that told of a loss that nothing was lost, and let the programs work
       again, both as step 1 says of files that are there unharmed, also of one that cannot be told so, tell the owner of
       the data that no row was lost, and see that the file is not moved again while a program has it open. You are done,
       and take no further step here.
     - In every other case, also where nobody can say, take the case below of two programs with different `-shm` files, also
       where one program alone runs. In place of its copy of `F` and `L` make two, each in a new folder, under the names of
       `F` and of `L`: `T` with the log at `L`, and `T` with the log that has the name of `T` and `-wal` after it. Where one of
       the logs is not there, or has no bytes, that copy is of `T` alone. Each is one answer more. Leave the link where it is.
       In its last point, which sends you to step 5, and in all that step 5 has you do, `F` is `T`, and `L` is `T` with `-wal`
       after it. Move the log and the `-shm` file that stand beside the link to a new folder too, once every program is ended.
   - *A link is at `F`, and `sudo lsof 'F'` does not name the program*: the link leads to another file, or to none, and the
     program's own was moved or deleted. Take the case *Anything else* below. `F` is `T` in all that follows, and `L` is `T`
     with `-wal` after it, but what stands beside the link is of the program that said so: copy it to a new folder first.
   - *A link is at `L`, or at `F` with `-shm` after it*, and `F` itself is a file. SQLite opens the database by no such link,
     and says "unable to open database file". Where `sudo lsof` with that path names the program that said so, whoever runs
     the programs says that none was started and nobody opened the file with `sqlite3` between the move and the link, and no
     program told of any other loss, nothing was lost: move the link to a new folder, put back in its place the file to
     which it led, with `sudo mv`, and go on as in the first of the two points above, from where you have put the file back.
     This step's own words, and those that come by your own doing, are the same as there, with the path of this link in the
     place of `F`. In every other case that file counts as lost: go on with the cases below.

   An open that was refused with the code 522, or because "a database that this process has open already" had lost a file, can
   have left two files that hold no row: a log of no bytes at `L`, of which a program says "another file is at" `L`, and at `F`
   a new file of 4096 bytes, in a copy of which, in a new folder, `sqlite3` shows no table by `.tables`.
   - Look at `L` first. **Where a log with bytes is there, move neither away for this**: a young database looks the same by
     its file alone, as its tables and rows are all in its log still. A program that opened the path after the files were
     lost can have written them, also where it has ended, and confirmed them. Where no file is at `F`, or an empty one, do
     not open that log with `sqlite3`, which shows nothing of it and deletes it: copy it to a new folder, and take what is
     said here of its rows once a step below has had them read out. Where a file with bytes is at `F`, copy the two together
     to a new folder, make a second copy of that, open it with `sqlite3`, and show the owner of the data its rows before a
     step below moves the two: they say whether they want them beside those of the running programs. Where they do, "Join two
     databases that each have rows" below says how.
   - Where no log is at `L`, or one of no bytes, take such a file, and such a log, as left by that open where `sudo lsof`
     names no program for its path. Move it to a new folder then. No other file is meant: one that has a table, or more bytes
     than that, stays. From then on nothing is at that path. Do not leave the file there: opened once more, it is an empty
     database that looks sound.

   Then take the first of these that is so:
   - *No program has the database open, as the one that said so has ended, none told of a copy or gave rows, and a file with
     bytes is at `F` that was damaged, cut or written over.* A program that told of a copy can have given rows which the file
     at `F` lacks: the case *Anything else* is for that. Otherwise the rows are in the files alone. Take "Read the rows out of
     a damaged file" below, in place of steps 3 to 5 here, as one whom the words of an error sent there.
   - *A program still runs that has the file at `F` open, and that file or its log was emptied, cut or written over*: "A log
     without its database" below says before its steps how to tell. What a program with another `-shm` file wrote into the log
     is not meant, but the case of two such files below. Its numbers are those at the path, and yet it alone has the rows. End
     nothing.
     - Where it told of a copy, nothing was written after it, and `F` is still empty, go on with the next case, and ask
       for no other copy there: that one will do.
     - Otherwise, and where the log that it has open is at `L`, copy what is at `F` and at `L` together to a new folder too,
       as the end of a program writes into the file, and write down its owner and its permissions. Then take "Have a running
       program give its rows" below with each program that has the database open, which also ends it, and then steps 3 and 5
       of "A log without its database", in place of steps 3 to 5 here.
     - Where that log is not at `L`, go on with the last case.
   - *One copy has everything.* It has where all of this is so:
     - a program wrote one, and can be told to write another, or no other program had the database open since it told of its
       copy. Of one that has ended nothing shows the three numbers: what is at a path below counts as its own only where none
       of its messages names that file as lost and nobody has started a program with the path since. Where nobody can say,
       take the case *Anything else*;
     - every other program that has the database open has the same three numbers as that one;
     - nothing is at `F`, or an empty file;
     - nothing is at `L`, or the program's own log. Any other, an empty one too, is that of another program;
     - nothing is at `F` with `-shm` after it, or the program's own. By any other, a program that may have ended since wrote
       into the log, and the copy lacks that;
     - no other file was at `F` since the file was lost, not for a moment either: no message of a program says "another file
       is at", and whoever runs the programs, the backups and the deploys knows of none. A program that opened such a file can
       have written the log into it, and the copy then lacks those rows with no error. Where one was there, or nobody can say,
       this case is not so: keep that other file, as it can have them, and take the case *Anything else*;
     - neither the log nor the `-shm` file was lost while the program's own file was at `F` still, not for a moment
       either. A program that opened `F` then can have changed or deleted rows in the file, which the program that has
       it open still has in its memory, and the copy lacks them with no error, for good. Where one went first, this case
       is not so, also where the file is gone by now: go on to the cases below. Ask whoever runs the programs and the
       machine whether they know of one that went first, and look at every message of a program, its first one above
       all, as a later one names all that is gone by then, in whatever order it went. They are read
       as `aCopyCanLackRows` of `db.lossMet` reads the looks: each part between one ", then" and the next is a look. One
       part is enough for this case not to be so, where it
       - names the log or the `-shm` file, and not the file;
       - says "another file is at" of the file, of the log or of the `-shm` file;
       - names the file and the `-shm` file, and not the log;
       - says "then no file was lost any more": the file was back at `F` for a time, with what another program can have
         changed in it;
       - says "the system did not say whether" one of the three is lost: that one can have been back, or another program's.

       Where each part says "nothing is at" of the file alone, of the file and the log, or of all three, and nobody knows of
       one that went first, they count as gone all together, and the copy has everything. Of an emptied file, with which the
       case above sent you here, read "was emptied" as "nothing is at";
     - no program opened the file under the name or in the folder that it has now, where it was moved or renamed. One that did
       can have changed or deleted rows in it, which the program that has it open still has in its memory, and the copy lacks
       them with no error. No message shows it: `sudo lsof` with the file's path of now names a program that has it open still,
       and whoever moved the file and whoever runs the programs know of others. Where one did, or nobody can say, this case is
       not so.

     The copy that the program told of lacks what the others wrote after it. So end the others first, each by its own way or
     by `sudo kill <pid>`, and through the supervisor where it has one. **After the last of them has ended, have the program
     write another copy, to a new path**, and go on to step 3 with that. Where no other had the database open since the
     program told of its copy, that copy will do, also of a program that cannot be told anything.
   - *A program that still runs has the file and the log at the path, and another `-shm` file than another program that has
     the same file and the same log open, or than the one at the path, or its `-shm` file is gone from the path and none is
     there.* A program whose file or log is another one, as where one was started after the files were moved, is not meant,
     but the last case. The two wrote over each other's rows in the one log, also where the other has ended. So a copy of one
     can lack rows that it confirmed itself, which its memory alone still has.
     - Copy what is at `F` and at `L` together into a new folder, and look at it in a second copy of that folder, as
       `sqlite3` can change it: where a program has ended, its rows are in no other place. It is one answer more, though it
       can be damaged.
     - **Have each give both, before you end the first**: every key and then a copy to a new path, by the steps 1 to 8 of "Have a
       running program give its rows" below, up to where step 8 ends the program. The copy is asked for where step 8 says so,
       after the owner of the data has named the rows that are missing, and not before. Keep all the answers, the copy that a
       program told of too. Ask the owner now which rows are in none of them, as nobody can be asked for more once the programs
       are ended.
     - Write the rows that the owner chose there into the database of the rows alone of that program. Write down the owner
       and the permissions as step 4 says, and end them all. What one of them writes at its end is one more answer. Of a
       program that had ended before and gave nothing, the copy of `F` and `L` is the answer. Where `sqlite3` says
       "malformed" of that copy, or its `PRAGMA integrity_check` says anything but `ok` and the lines that step 5 of "A file
       that was replaced during the open" excuses, asked for as that step says, take step 2 of "Read the rows out of a
       damaged file" below with a new copy of the two, but for its last point, which begins with "Where there is a backup":
       the `rows.db` that you then have is the answer, and that copy is not taken as the backup.
     - Take the copy that lacks the fewest rows as the backup in "Write copied rows into a backup" below. That of `F` and
       `L`, with its log, is one of those to choose from. Make its database of step 1 for each program apart, as the
       statements of one replace a row of the other that has the same key. Then take its step 2 with one of these databases,
       or one of the other copies, and once more with the next one and with the file that came out as the backup, until each
       row of every answer is in that file, under its own key or under the new one that it was given. The programs can have
       given one key to two rows, which both hold: that step says what to do with them. A row that has a new key by then is
       the same row in the next answer, though a comparison by the old key names it: do not write it again. So keep the list
       of the old and the new keys of each time, with the program whose rows they are, and give each column of a row of that
       program which you write in a later time, and which refers to an old key on that list, the new one. It also brings
       back a row that one of the programs had deleted.
     - Tell the owner which rows are in none of the answers, and go on to step 5 with the result.
   - *Anything else.* Another program can have rows that the copy lacks, or the rows are in the running programs alone. Go
     by what `ls -l` says is at the path now, and take the steps of another section to their end, in place of steps 3 to 5
     here. The copy, where there is one, is what this program gave. One whose message says "No copy was written" has given
     nothing yet, and has rows in its memory that may be in no other place: the last part of this case, on a log or a
     `-shm` file that was lost while the file was at `F`, is for it.
     - A file with bytes is at `F`: take "A file that was replaced during the open" below, from its step 1. Its steps hold
       here too, also where the file is the program's own and the log is lost, with the `-shm` file or without, and though no
       open failed.
     - No file is there, or an empty one, and a log with bytes is at `L`: take "A log without its database", from its step 2.
     - Neither is there: take "An empty file without a log" below, from its step 2.

     **Where the log or the `-shm` file was lost while the file was at `F`, where a program opened the file under the name or
     in the folder that it has now, or where nobody can say, have each program that has the database open give both before you
     end it, also where a step there would end it without**: every key and then a copy to a new path, by the steps 1 to 8 of
     "Have a running program give its rows" below, up to where step 8 ends the program. The copy is asked for where step 8
     says so, and not before. Where its log was deleted, take that out of it before you ask, as step 2 of "A log without its
     database" says, and run `sudo kill -CONT <pid>` then, as the program is stopped by that and answers nothing. Take it out
     once more after the copy, as step 8 there says, and leave the program stopped: the end of which step 8 speaks there is
     not for you, as it comes later, by the section named above that you are in or go to. Write the rows that the owner of the
     data chose there into the database of the rows alone, and keep that. The program's file, though it was renamed or deleted
     since, can lack rows that the program's memory still has. Then go on with that section where you were in it, or from the
     step named above where you had not begun it: it says when the program is ended.

     **Before you open the database again, compare what you are about to open with these answers too**, also where you have
     put it at the path already. Copy the file, with the log and the journal that go with it, to a new folder, and look at it
     there. Where `sqlite3` says "malformed" of the two, or its `PRAGMA integrity_check` says anything but `ok` and the lines
     that step 5 of "A file that was replaced during the open" excuses, asked for as that step says, the log fits the file no
     longer, as a program changed the file without it. Take the second point of step 4 of "A log without its database" with
     the two first, and compare the file with which that ends.

     A row that was given a new key by a step is not lacking: look for it under that key. Where it lacks one of their rows,
     or has another value for one that the owner has not chosen yet, open that copy with `sqlite3`, and give it `PRAGMA
     journal_mode = DELETE`, which writes the log into it. Then take "Write copied rows into a backup" below, with that copy
     as the backup. Its step 2 begins with the case of two programs that had different files, or different `-shm` files:
     look whether it is yours. A copy that a program wrote is the database of step 1 there as it is: take a copy of it, and
     begin with step 2.

     **Where it lacks none, and you have added no row, go on with the step there as it stands**, with the file and with the log
     that it has you put beside it: that log can have rows that the file alone lacks. What follows is not for you then.

     **The file to which you added rows, or in which you joined two databases, has its log in it already. An old log or a
     journal beside it takes the added rows out again, or damages it, without a word.** So put that file at the path in this
     one way, whichever step you came from, and in place of what that step says of a file and a log at the path:
     - See that every program that had the database open is ended. Where the step from which you came has not had you end one
       yet, end it now, as each has given every key and a copy: by `sudo kill -KILL <pid>` where it is stopped, and otherwise
       by its own way or by `sudo kill <pid>`. One that runs on can write its log over the file that you put there.
     - Move what is at `F`, at `L`, and at `F` with `-journal` after it to a new folder, also what you have put there yourself,
       as by step 4 of "A log without its database". Put none of them back.
     - Copy the file to `F`, with no log and no journal beside it (an old `-shm` file may stay), and give it the owner and
       the permissions, as the third rule says.
     - Open the database again, once the last paragraph of this case was done and the owner of the data was told, as is said
       above the steps of "A log without its database". Then you are done, and take no further step of the section that you
       came from.

     One thing comes before the database is opened again, by that step or by another. Two programs that had different files
     can each have rows that the other lacks, also under the same keys, and a backup lacks what came after it. So compare
     what you are about to open with each copy and with what the owner of the data knows of, and tell them which rows it
     lacks. Look in what the programs told and confirmed, too: a row that no file has can stand there whole, and the owner
     says whether it is written in: under its key, or, where another row has that key by now, which of the two gets a new
     one. Tell them too that a log which you keep, or a file which the end of a program left, may still hold some. Have them
     say whether it is opened so: once it is open, new rows take the keys of those that are missing. Where they want the
     rows of two programs that had different files in one database, take "Join two databases that each have rows" below
     before that. Keep every file.
3. **Look at the copy** as "Have a running program give its rows" below says. Where the owner of the data misses a row in it,
   take the steps there before you end the program.
4. **Write down the owner and the permissions of the lost file, and then end the program.** The third rule asks for them, as
   the copy may be read by its own owner alone. On Linux `sudo ls -l /proc/<pid>/fd` shows which number the file has, and
   `sudo ls -lL /proc/<pid>/fd/<number>` its owner and permissions. The program is not stopped for that. End it by its own way
   or by `sudo kill <pid>`, and through the supervisor where it has one. One that ends as is said above leaves a file
   `do-not-open-…` in its folders now, also where you ended it.
5. **Put the copy at `F`**: take step 3 of "A log without its database", and then its step 5, with the copy as the file
   that you have. A database file that you found elsewhere does not take its place. Where you come to put such a file at
   `F` all the same, as the copy cannot be read, the point of that step 5 which begins with "Where no program gave a
   copy or rows" has it checked first, also where no log was found for it anywhere.

## Before you open a database that was moved

SQLite finds the log of a database by the name of its file alone: it is the path of the file with `-wal` after it. The log
can hold the last writes, which are in no other file, where a program that had the database open was killed or runs still. A
file that was moved or renamed without its log opens without a word and without them. And after a write that is made so, that
log must not stand beside the file again: it damages the database then. So take these steps before a program is given the new
path. Nothing is wrong yet, and where the two were moved together you are soon done.

`F` is the new path of the file here, and `L` is `F` with `-wal` after it. Where the path that programs are given now is a
link, or leads through a folder that is a link, as `current/app.db` can, `F` is the path of the file itself, to which it
leads: `readlink -f '<path>'` prints that. A program that is started with such a link is one that is started with `F`, in
all that follows. Where a step here sends you to another section, its `F` and its `L` are these two, those of the new path.
Delete nothing in these steps.

**The old path is that of the file itself too: the one that it had as programs had it open last.** SQLite keeps the log
beside the file, under the file's own name, and never beside a link. So where programs were given a link, or a path through
a folder that is a link, the old path is the one to which that led **then**, and the old folder and the old name are those
of that path, and not those of the link. Where the link leads now, or that it is gone, does not tell it, unless somebody
knows that nobody changed it since: a move by a new link changes it, and the path that programs are given can read the same
before and after. Learn the old path now, before step 1 ends a program:

- From who moved the file or changed the link, or from what the script that did so has written down. Where they do not know
  whether what they name was the file itself or a link again, and no log with bytes is beside it, nobody knows the old path.
- From a program that has had the database open since before the move: `sudo lsof 'F'` names it, and `sudo lsof -p <pid>`
  shows where the log that it has open is now, with `-wal` at the end of the name. Without that `-wal` it is the old path,
  where the log was not moved. The file itself is shown there by its new name.
- Where neither tells it, nobody knows the old path, also where the link is known, and also where the file has kept its
  name. Steps 2 and 3 say what is done then. That no log is found beside the link does not say that the last program closed
  the database.

**Where the old path is `F` itself, the file was not moved**, as where a link that leads to it was renamed or made. A link
that was pointed elsewhere led to another file before, also where that was copied and `F` is the copy. Ask who did it
whether the file was left where it was, under its name, and no other one was put in its place. Look at the path that
programs were given before, as the first point of step 1 says. Where who did it says so, the file's log and its journal are
beside it still, where it has any. Copy the file and these together to a new folder, move none of them, end no program, and
take of the steps the last alone, step 5. Where the owner of the data misses a row then, end the program, and take all the
steps. Take them too where they do not say so, or do not know where the old link led.

1. **End each program that has had the database open since before the move, and start none before step 5.**
   - Run `sudo lsof 'F'`, with the quotes and as root, for the reasons in step 1 of "A log without its database" below. It
     names each program that has the file open, by whatever path it opened it. Where there is none it prints nothing but
     warnings of other file systems, and ends with the exit status 1. Run `sudo lsof +L1` too, which lists the open files of
     every program that were deleted: the old path is in it where a move to another volume deleted the file or the log under
     a program. Then look at the old path itself, and at the one that programs were given before the move where that is
     another, as that of a link: `readlink -f '<path>'`, and `ls -l` with what it prints. That no file is there is as it
     should be, and so is that it prints `F`, by a link or by a folder that is one now. Any other file there is one that a
     program made since, as a new database, or the one of which `F` is a copy: `sudo lsof` with that path names the program
     that has it open, and that is ended too. Copy the file with its log then, and show the owner of the data its rows.
     Where they want them, take "Join two databases that each have rows" below before step 5, with it and with what is at
     `F` and at `L` then, move these two to a new folder, and copy the joined file to `F`, without a log. Where a program
     made the file at that path since, move it away with its log too, to a further new folder: a program that is started
     with that path would go on in it. No other program need be looked for, as one that has the file not open has no row of
     it. But see that none is started with the old path, or with a link that still leads there, by itself or by a
     supervisor: it could make a new database there.
   - Ask who moved the file, and who runs the programs, whether one was started with `F` as its path since the move, as steps
     3 and 4 go by that. One that was may run on, but where step 3 ends it. Where the two commands named no other program
     with the file or its log open, go on to step 2. For each other one that has one of these open, take the one of the next
     two points that is so.
   - *`sudo lsof +L1` names neither the file nor the log of the program, and nobody emptied one of the two or wrote over it.*
     End the program by its own way or by `sudo kill <pid>`, and where a supervisor starts it again, through the supervisor.
     See that `sudo lsof 'F'` names it no more, and only then go on. While it runs, move no log: it writes into it still.
   - *In every other case* the program can be the only one that has the rows. End nothing, and take "A log without its
     database" below to its end in place of the steps here.
2. **Look for the log and the journal of the database**, with `ls -l` in the old folder and in the new one: each file with
   `-wal` or with `-journal` in its name.
   - One of 0 bytes holds nothing, and counts as none in what follows. One with `-shm` in its name holds no rows. Leave them
     where they are.
   - **Copy the file, and each one with bytes, each to a new folder of its own, before one is moved or a program opens the
     file**: what comes next can change them or delete them.
   - Where the two folders are one now, by a link, what is in it counts once.
   - Where the old folder is gone, or is empty, ask who moved the file, or who runs the machine, whether its disk is
     mounted. Where the folder was renamed or moved as a whole, all that was in it is in the new one. Where the disk is not
     mounted, the log can be on it: have them mount it before you go on. Where nobody can say it, go on as where nobody
     knows the old path.
   - Where nobody knows the old path, no log and no journal counts as the file's own by its name, and that the new folder
     has none says nothing. Look on the whole machine then: `sudo find / -name '*-wal*' -size +0c` lists every log with
     bytes, also one that got a longer name. Where another program than one with this package wrote the database, look for
     `'*-journal*'` in the same way. Leave out your own copies, and those of which whoever runs the program that writes them
     says that they are another database's. Copy each of the others as above.
3. **See that the file's own log is at `L`, and no other.** Take the first of these points that is so, and no other:
   - *Nobody knows the old path.* The file's own log can be in a folder of which nobody thinks, also where one is at `L`.
     Take the last of these points with the one at `L`, where there is one, and with each that you copied from elsewhere in
     step 2. Where there is none at all, or none is the file's own, tell the owner of the data that the last writes can be
     missing. Go on to step 4.
   - *No log with bytes is in the two folders.* The last program closed the database, which leaves none. Where that program
     was killed instead, or the machine went down, there was one: look on the whole machine for the old name of the file
     itself with `-wal` after it, and not for that of a link, as by `sudo find / -name 'app.db-wal'`, and take the last of
     these points with each that you find, as another database can have that name too. Where you find none, tell the owner
     of the data that the last writes can be missing. Go on to step 4.
   - *One is at `L` itself, and who moved the file says that this log stood beside the file and was moved there with it.* It
     is the file's own. Leave any other where it is, tell the owner of the data of it, and go on to step 4.
   - *One is at `L`, a program was started with `F` since the move, and no other log with bytes is in the two folders.* It is
     of that program, and the file's own. Go on to step 4.
   - *One has the old name of the file with `-wal` after it, in the old folder or in the new one, and is the only one with
     bytes; no other file than `F` was found at the old path in step 1; no program was started with `F` since the move; and
     who runs the programs says that none has made a database at the old path since the move, whose log this could be.* It
     is the file's own, and was left behind, or was moved and not renamed with the file. Put it at `L`, before any program
     opens the file there. Where a log of 0 bytes is at `L`, move that to a new folder first. For a file that was moved from
     `old/app.db` to `new/main.db` it is this where the log is in the old folder, and
     `mv 'new/app.db-wal' 'new/main.db-wal'` where it is in the new one, with `sudo` before it where the files are another
     user's:

     ```sh
     mv 'old/app.db-wal' 'new/main.db-wal'
     ```

     Then go on to step 4.
   - *In every other case nothing says whose a log is*, as where one is in each folder, where a file is at the old path
     still or again, where a program can have made a database there since, or where a program was started with `F` while the
     log was left behind. End the programs that run on `F`, by their own way or by `sudo kill <pid>`. Take "See whose a log
     is" below for each log with bytes that is there after that, with the file at `F`, and come back here with what it says
     of each. Then take the one of these that is so:
     - *One is the file's own.* Where it is at `L`, leave it there. Where it is not, move what is at `L` to a new folder,
       and then move that log to `L`. But where a file with bytes stands beside that log under its name, as the one of which
       `F` is a copy, the log is that file's too: copy it to `L`, and leave it there.
     - *Two are,* as one that was left behind and one of a program that was started with `F` since. Each has rows that the
       other lacks. Move the file at `F` and the log at `L` to a new folder. Take "Join two databases that each have rows"
       below: its two databases are the file with the one log, and the file with the other. Copy the joined one to `F`,
       without a log.
     - *None is.* Move what is at `L` to a new folder. Where you come back with a file to which the rows of a log were added,
       move the one at `F` to a new folder too, and copy that one to `F`, without a log.

     Last, move each other log that you looked at in the old folder or in the new one to a new folder, as who takes these
     steps again would take it for one that was left behind. One beside a file at the old path is that file's, and stays. So
     does each that the search of the whole machine found and that is not the file's own: it is another database's. Tell who
     runs the machine of one that has no file beside it.
4. **See that no journal of another database is at `F` with `-journal` after it.** By a journal with bytes SQLite writes
   over the file as it opens it. Where none with bytes is in the two folders, and step 2 found none elsewhere, go on to step
   5.
   - Where only programs with this package wrote the database, no such journal is its own. Move one that is there to a new
     folder.
   - Where another program wrote it, in another journal mode than WAL, and was killed, the file is not whole without its own
     journal. It is its own where who moved the file says that they moved it with it, or where it has the old name, and all
     else is so that the point of step 3 on a log with the old name asks. Put it there as the log above, and move any other
     that is there to a new folder.
   - Where nobody knows whose it is, copy the file with the journal under that name to one new folder, and the file alone to
     another. Open each copy with `sqlite3`, and give it `PRAGMA integrity_check`. Where one alone says `ok`, do as in that
     one. Where both do, show the owner of the data the rows of the two, and do as they say.
5. **Give the program `F` as its path, or a link that leads to it, and start it**, and each program that you ended too. It
   has to be allowed to write the file, the log and the folder. In code that uses this package it opens the file as
   `.mustExist`, which makes no new database where the path is wrong. Have the owner of the data see that the last rows are
   there, and tell them of a longer piece of work, such as an import, that a program was in the middle of as it ended. Keep
   every copy until then.

## A log without its database

An open throws `SQLiteError.logWithoutDatabase` where the file of a database is missing or empty, and its log is still there
with bytes in it. Something deleted, renamed, moved or emptied the file. The log may hold the last writes, which may be in no
other file, and the open left it as it was. The open is not tried again before the steps are taken, for the reason that
stands above those of "An empty file without a log" below. These steps save what can still be had. What a running program has
is gone with its end, so a step that is taken wrong, or before its turn, loses rows.

Where the database was deleted on purpose, and nobody needs its rows, the steps are not for you. End the programs that use
it, and then delete the log.

Where the program was given a wrong path, the steps are not for you either. This is for who comes from the words of an
error: where a step of another section sent you here, go on below. The folder looks the same in each of these cases, a log
and no file, so ask who set the path, and the owner of the data, and go by what they say:

- *No database of this program was ever at this path*, as it is mistyped, or is that of another program. Then the log is
  another database's, and can have its last writes. Leave the log and all else there as it is. Tell whoever that database
  belongs to, or who runs the machine where nobody knows whose it is, that its file is not there and its log is, and that a
  program can have it open still, which is not to be ended before they have taken these steps. Give your program the right
  path. You are done.
- *The database was at this path, and somebody moved or renamed it, and says where it is now.* Then this log can be its own,
  left behind with its last writes, or that of a program that made another database here since. Leave it there, and take
  "Before you open a database that was moved" above: the path from which the file was moved is the old path there.
- *In every other case*, and where one of them does not know, or they do not say the same, take the steps here.

The steps name two paths by a letter:

- `L` is the path of the log, which ends in `-wal`. The words of an error name the two paths after their link to steps with
  these letters, whether or not a log is there; "Before you open a database that was moved" says itself which two it means.
  Those of `noFile` name none where the path leads through a file in the place of a folder: `F` is then the path that was
  opened, with that folder back. Nor do those of a `cannotOpen` that refuse a relative path as the folder that the program
  runs in was deleted: `F` is then that path in that folder. A program reads `L` as the `log` of `logWithoutDatabase`,
  `emptyFile`, `noFile` and `cannotOpen`. Where the name is not UTF-8, take it from the folder.
- `F` is `L` without that `-wal`. The file of the database belongs there. Where a program opens the database by a link, `F`
  is the target of the link.

Three rules hold for all of them:

- Delete nothing.
- Make a new folder for each thing that you copy or move away, as files of two moments have the same names. A file and the
  log of the same moment are one thing, and go into one folder.
- Where a folder on the way to `F` is missing, make it again before you put a file there, but never before its disk was seen
  to be there, as is said right above the steps: on another disk it is the wrong folder. Give each such folder, each file
  that you put at `F` or at `L`, and a database that is newly made at `F`, the owner and the permissions that the lost one
  had, with `sudo chown <user>:<group> <file>` and `sudo chmod <mode> <file>`. A file that somebody put there since does not
  show them. An open that may not write a file is refused, and a copy made with `sudo` belongs to root. `ls -l` shows what
  the lost file had where it was renamed or emptied. Where it was deleted, look while a program still has it open, as "Take
  a deleted file out of a program on Linux" below says. Where none has, take those of its log: SQLite gives a log the
  permissions of its file. Where that is gone too, nothing shows them any more: take the user that the program runs as, and
  `600` until the owner of the data says otherwise. A folder that was deleted no program shows: give it those of the folder
  above it, and see that the program may make files in it.

A database is its file, with the log and the journal that stood beside it at the same moment. Pieces of two moments give a
damaged database, or one that lacks rows and that `PRAGMA integrity_check` still calls `ok`. A file at `F` with `-shm` after
its name holds no rows: leave it where it is.

Two things hold for every step of this section, and for those of the other sections that send here:

- **A file that was cut, or written over in its place, as by `cp`, counts as one that was emptied, and not as one that was
  renamed**, also where it was moved since and has a new name. So does a file whose log was emptied, cut or written over. A
  program that has it open can be the only one that has its rows, and gives them before it ends. Where no program has it open,
  the file and its log can hold the rows still, and step 5 has them read out. Neither the numbers of the files nor `/proc`
  show it, as it is the same file still. It shows by the program, which says "malformed", "not a database" or a disk I/O error
  of the code 522, or that its file was emptied; by the file, wherever it is now, where `head -c 15` of it prints
  something else than `SQLite format 3`; or by somebody who knows what was copied over it. That a file is small beside its log
  is no sign of it.
- **The steps hold too where a wrong file stands at `F`**, once that one is moved away: "A file that is no database" below
  does that, and sends here. A program that has another file open than the wrong one has the lost database, and its file was
  deleted or renamed.

**Where a step says to open the database again, and a program gave rows or a copy because its log or its `-shm` file was lost
while the file was at `F`, or because a program opened the file under its new name, compare first** what is to be opened with
what it gave. The case *Anything else* in step 2 of "Watch the files of an open database" above says how. It also says how
the file goes to `F` to which you add rows then: never beside the log that a step here has had you put at `L`.

**Then tell the owner of the data, before you open it**, as new rows take the keys of those that are missing from the moment on
that it is open:

- what took the file or the log, or that nobody found it, as it can come back then;
- which rows are missing in what is at `F` now. To see where its rows end, copy it with the log and the
  journal that are beside it now to a new folder, and open the copy there with `sqlite3`. What the last key was, only the
  programs that ran and the people who use them may know;
- which files and logs you keep. Each may hold rows that are not in the database, also a log or a file of another database
  that was at the path. Where they want such rows in it, "Join two databases that each have rows" below comes first, and then
  the steps 3 and 5 of this section with the file that it ends with;
- whether a program that you ended, or that ended by itself, was in the middle of a longer piece of work, such as an import:
  ask who runs the programs. The database has a part of it then, though no confirmed row is lost, and the rest is to be done
  still.

Where rows are missing, or can be, have them say whether it is opened so. Where the path leads to a disk of its own, have who
runs the machine see that it is mounted before each start, from now on too. A program that ended with its files lost or
damaged, by itself or as you ended it, can have left a file whose name begins with `do-not-open` in each of the folders that
"Watch the files of an open database" above has it write into, and no start opens the database beside one: move each such file
away now, out of every folder. Then start a program that uses it, which opens it as `.mustExist` where a step names no other
way: as `.madeIfMissing` it makes another one where that disk is not there. See first that the path it is set to is `F`, or a
link to it, also where it was started with another since: beside the file at that one the two would part again. From then on,
and not before, you may also look at it at `F` with `sqlite3`.

**Where a step says to make a new, empty database, start the program so that it makes one where nothing is**, once each file
`do-not-open…` is moved away as is said above: by the way that it has for its first start on a new machine, which in the code
of this package is an open as `.madeIfMissing`. Do these things for it:

- See that nothing is at `F`. Move an empty file there to a new folder too, but only where `sudo lsof 'F'` names no program:
  one that has it open can be making a database in it now, and that one is the database then.
- Where a database was at `F` before, the third rule says what the folder and the new database are given. **Where none ever
  was, as at a first start, nothing was lost whose owner and permissions you could look up.** SQLite makes the file, the log
  and the `-shm` file in the folder as the user as whom the program runs, so that user has to be allowed to make files
  there:
  - The settings of the program or of its supervisor name that user, and `ps -o user= -p <pid>` where the program runs.
  - Where the folder is missing, make it, and each one above it that is missing, with `sudo mkdir -p '<folder>'`, once its
    disk was seen to be there, as is said right above the steps. Then give that user the folder of `F` alone, with
    `sudo chown <user>:<group> '<folder>'`.
  - `sudo -u <user> test -w '<folder>' -a -x '<folder>' && echo yes` prints `yes` where that user can make files in it.
    Where it prints nothing for a folder that was there before, ask who runs the machine, as other programs can use that
    folder too.
  - Leave the permissions of the new database as SQLite makes them, unless who runs the program says otherwise.
- Give the program `F` itself as the path of its database, and not that of a link. Through a link to nothing an open as
  `.madeIfMissing` makes the database at the link's target, and one as `.mustBeNew` is refused, as is one as `.mustExist`:
  of a program that you did not write you do not know which it is.
- Where the program keeps a note outside its database that says that the database was made once, as the code under "Tell a first
  start from a lost database" above does, it makes none while the note is there: ask who wrote or runs the program whether it has
  one, and where. Move the note to a new folder once all else here is done, right before the start that is to make the new
  database, and not earlier, as from then on each start makes one, also over what could still be saved. The usual start of the
  program is then its first one.
- Once the database is there, end the program, and start it in its usual way, with its usual path.

**Before step 1, and before you make a folder or put a file anywhere on the way to `F`, take "See that the disk of a
database is there" below**, but where it sent you here itself, or you took it already for this loss. Where a disk is not
mounted, the database is whole on it, and these steps would make another one in the wrong place.

1. **Find the programs that have the database open, keep every other one out, and copy the log.**
   - Run `sudo lsof 'L'` on the machine itself, with the path in single quotes. It names the programs that have the log open,
     each with its PID. Without the quotes it finds nobody for a path with a space in it, without root it leaves out the
     programs of other users, and in a container those outside it. It does not say so.
   - Run `sudo lsof +L1` too, which lists the open files of every program that were deleted. Where the name of `F` or of `L` is
     in it, that program still has the lost file or its log, also where another one is at that path now.
   - Neither names a program that has opened the file and read nothing yet, nor one whose file and log were renamed. So look at
     each other program that uses this database with `sudo lsof -p <pid>`. Where the file of the database or its log is in that
     list, under its old name or a new one, the program has the database open.
   - Where you cannot run `lsof` so, take every running program that uses this database as one that has it open.
   - End no program that has the database open. Where the file was deleted, those programs alone still have it. Where it was
     emptied, the end of one may copy the log into the empty file, and delete the log.
   - Let no other program open the database before step 4 or 5 says so, by this path or by another path or link that leads
     there, and see that nothing starts one by itself. Once the log is moved away nothing refuses such an open. It would make
     a new database at `F`, and its log would then be written over the file that you put there.
   - A running program that does not have the database open may try again, as the one that printed the error may. End it, by
     its PID. Where a supervisor would start it again, end it through the supervisor, but only where that ends no program
     that has the database open.
   - Do not look at the database with `sqlite3` or another tool before a step has said to open it again. It refuses nothing:
     it takes the path for a new database, and deletes the log.
   - Copy `L` to a new folder, where a log is there, also where you copied it before you came here, as programs may have
     written since. Where a file with bytes is at `F`, copy it into the same folder: the end of a program that has it open
     writes over it, and it can have rows of a file that something wrote there. Each later step can change these two or
     delete them.

2. **Save what the programs that have the database open still have, and then end them.** Where there is none, go on to step
   3.
   - Stop what gives these programs work: what they write after you saved their rows is lost.
   - Look what happened to the file. On Linux `sudo ls -l /proc/<pid>/fd` shows it: the file has a new name there where it
     was renamed, `(deleted)` after its name where it was deleted, and its old name alone where it was emptied. On macOS
     `sudo lsof -p <pid>` gives the file a number under `NODE`. Where `sudo lsof 'F'` names the program, the file was
     emptied. Otherwise `sudo find <volume> -xdev -inum <number>`, with the folder at which the volume is mounted, names the
     file where it was renamed, and nothing where it was deleted.
   - **Look what happened to the log that each program has open: the one at `L` need not be its own.** `/proc/<pid>/fd` shows it
     in the same way, with `-wal` in its name. It is the one at `L` only where that name is shown there without `(deleted)`. On
     macOS it is so only where `sudo lsof 'L'` names the program.
   - **Take out what was deleted, the file, the log or both, before any program ends, and before you ask one for its rows.**
     The last writes may be in the log alone, and what was deleted is gone with the end of the last program that has it
     open. On Linux "Take a deleted file out of a program on Linux" below says how, and leaves the programs stopped. On
     macOS no way is known, and on Linux you cannot where `/proc/<pid>/fd` is refused to you, as without root for the
     program of another user: take "Have a running program give its rows" below then, whatever happened to the file, in
     place of the points on the file that follow.
   - Go by what happened to the file of each program: two programs can have different files open. For each of them, take the
     one of the next three points that is so of its own file. **Where the log or the `-shm` file was lost while the file was
     still at `F`, or a program opened the file under its new name, have the program give every key and then a copy before
     one of these points ends it**, as the case *Anything else* in step 2 of "Watch the files of an open database" above
     says, after `sudo kill -CONT <pid>` where you stopped it: a program that opened the file meanwhile can have changed it.
   - *The file was renamed, or moved within its volume, and nothing wrote over it in its place*, as that one counts as emptied,
     which is said above. It is the very file of step 4, but where a program opened it under its new name and wrote to it: the
     second point there says what to do then.
     - Where the program's log was not deleted, end the programs. No row is lost by that: the log stays where it is, also one
       that was renamed with the file.
     - Where you took its log out, copy the file from where it is now to the folder of that log, under the name of `F`, and
       compare the copy with it by `sudo cmp`. The two are one thing, and that copy counts as the very file, but where a program
       wrote to the file after that log was lost: the second point of step 4 is for it then. Then run
       `sudo kill -KILL <pid>` for every program that has this file open.
   - *The file was deleted, or moved to another volume, which deletes it here.* The copy that you took out counts as the very
     file of step 4, but where a program wrote to it after its log was lost, as above. Run `sudo kill -KILL <pid>` for every
     program that has this file open, as what they would write now is not in it.
   - *The file was emptied.* The programs alone can still give its rows. Where you stopped them to take a log out, run
     `sudo kill -CONT <pid>` for each, keep that log, and put it beside no file. Take "Have a running program give its rows"
     below.
   - End a program by its own way or by `sudo kill <pid>`, and where a supervisor starts it again, through the supervisor. Go
     on only when every program that had the database open is ended. While one runs, the open of a file that you put at `F`
     can fail with a disk I/O error, or the program's end writes its log over that file.
   - Where no file was at `F`, or an empty one, and the end of the programs left one with bytes there, move it to a new
     folder. It was made of the log alone, and may lack pages.

3. **Move a journal away.** It is the file at `F` with `-journal` after its name. Where there is one, move it to a new
   folder. It belongs to another moment, and by it SQLite would cut the file that you put at `F` to no bytes, and delete the
   log.

4. **If you have the very file that the log was written beside, put it back.** Where you do not, or do not know it, look whether
   one of the points below says what to do with the file that you have, and otherwise go on to step 5.
   - The very file is the one which the last program to write to the database had open. It is still that file where it was
     renamed, where it was moved within its volume, and where it was moved anywhere while no program had it open. It is not a
     file that was put at `F` later.
   - It is no longer the very file where it was emptied, also where the end of a program wrote the log into it, or where a
     program wrote to it without its log: one that opened it under another name, or one that opened it at `F` after the log
     was lost from `L`. Where nobody can say whether one did, take it as the very file: the comparison before the database is
     opened again, which is said above these steps, shows what it lacks. **Of a file that was written to without its log,
     that log can have rows that the file lacks**, and the two together can be damaged. The log is the one that was left
     behind at `L`, or the lost one, which you took out of a program or found under another name. Count a file as such a one
     also where two logs have bytes: one beside it, with its new name and `-wal` after that, and one at `L`. Once no program
     has the database open, do these in turn:
     - *Write the log of the program that wrote to it so into it*, where one with bytes is there: beside the file, with its
       name, or at `L` where the file was at `F` as that program wrote. Copy the two to a new folder, the log under the name of
       that copy with `-wal` after it, open the copy with `sqlite3`, give it `PRAGMA journal_mode = DELETE`, which answers
       `delete`, and end `sqlite3`. That copy is the file in the next two.
     - *Take "See whose a log is" below with that file and its former log*: the one at `L`, or the copy of that log which you
       made in step 1, where it is gone from there, or the lost one. The log that you wrote into the file is none of those for
       which step 4 there has you look. Where no such log with bytes is anywhere, leave this out.
     - *Take step 5 with the file that you have by then.* Where the log is the file's own by "See whose a log is", that is the
       file of step 1 there into which `sqlite3` wrote the log. Where it is not, it is the file with which that section ends.
   - A copy counts as the very file only where it was made byte for byte, as by `cp` or by a move to another volume, and no
     program wrote to the database after the copy was begun. After such a write, rows can be missing from both your copy and
     the log.
   - Where two programs had different files open, each file goes with the log that the same program had, as that log is once
     the program is stopped or ended: the copy of step 1 can lack its last writes. Copy each pair to a folder of its own,
     under the names of `F` and of `L` also where one of the two was renamed, as SQLite finds a log by its name alone, and
     have the owner of the data say which goes to `F`. The other is kept. Where they want the rows of both in one database,
     take "Join two databases that each have rows" below, and step 5 with the result.
   - Where no program had the database open, look for the file yourself, as it can have another name or be in another
     folder: in the folder of `F` and in those around it, and ask the owner of the data and whoever works on the machine.
     Where nobody knows whether a file that you find was moved there or is a copy, take "See whose a log is" below with it
     and the log that stands beside it, or else the one at `L`; where both have bytes, take the second point above. Where
     the log is the file's own by that, count the file as the very one, and tell the owner of the data that it can be a
     copy, and that a change made between the copy and the beginning of the log is missing then, which nothing shows. Where
     it is not, take step 5 with the file that you have by then.
   - A copy that is known to be made by `VACUUM INTO`, by `db.writeCopy(to:)`, by `.backup` or from a dump never counts,
     however new it is, and the log can damage it. Take step 5 with it.

   With the very file in hand, do this in this order:
   1. **See that the file's own log is at `L`.** The log of another database can open with the file as a sound database, which
      has rows of the other and lacks its own. Its own is the first of these that there is:
      - the log that you took out of the program that had this file open;
      - the log that this program was shown to have open under another name, or that stands beside the file where you found it,
        with that file's name and `-wal` after it. Look there also where no program had the database open: a log is often moved
        or renamed together with its file. Where no log with bytes is there, and none at `L`, ask who moved the file what else
        they moved or deleted, and look on the whole machine for the old name of the file with `-wal` after it, as by
        `sudo find / -name 'app.db-wal'`. Another database can have that name too: take "See whose a log is" below with this
        file and each that you find;
      - the log at `L`, where the program had it open together with this file. Where no program had the database open,
        nothing tells whose it is: take "See whose a log is" below with this file and this log, unless you did so when you
        found the file. Where it says that the log is the file's own, it is of this third kind. Where it says that the log
        is not the file's own, it has you look for that under other names. One that it finds is of the second kind here.
        Where it finds none, there is none of the three: go on to step 5 with this file, or with the one that it made of
        this file and the rows of the log.

      Where it is one of the first two, move the log that is at `L`, if one is there, to a new folder, and copy the file's
      own log to `L`, also one of no bytes. Where it is the third, and is gone by now or has no bytes, and no program wrote
      to the database after you copied it in step 1, copy that copy to `L`. Where a program did write after that, or you do
      not know, or there is none of the three, go on to step 5 with this file. Without its log it lacks the last
      writes, and it can be damaged, which step 5 has you look for. Do all this before the file is at `F`: an old log that is put
      under a database in use damages it.
   2. Copy the file to `F`. Where one is there by now, such as an empty one, move that to a new folder first. But where the
      very file itself is at `F` already, as somebody put it back, or mounted its disk again, copy nothing, and move nothing
      away from there.
   3. Open the database again, once it was compared with what the programs gave and the owner of the data was told, both as is
      said above these steps. The open reads the file and the log. You are done, and do not take step 5.

5. **With any other file, or with none, move the log away first.** Such a file is a backup, any copy that does not count in
   step 4, or the very file where its own log is gone. The log would damage it.
   - Move what is at `F` and what is at `L` to a new folder, and never put the log of step 1 back.
   - **Where somebody deleted the file's log, and no program has it open**, no step here gets it back. A snapshot of the disk can
     have it, or a program that looks for deleted files, but each byte written to that disk can take the place of the log's. So
     before you copy anything more to it, ask who runs the machine, and the owner of the data, whether that is to be tried, and
     make the copies of the steps on another disk where you can.
   - Where you have a file in which you joined two databases, to which you added the rows of a log that does not fit it, or
     into which its own log was written and that says `ok` by `PRAGMA integrity_check`, copy it to `F` as it is, without a
     log, and add no backup to it. Of the next five points take none. **But where a program gave rows by reads that this
     file lacks**, take the next point first, with this file as the backup there, and copy the file that you have then. A
     row that this file has under a new key is not lacking.
   - Where a program gave rows by reads, take "Write copied rows into a backup" below, also where it gave a copy too, and
     copy the file that you have then to `F`.
   - Where a program gave a copy by `db.writeCopy(to:)`, and none gave rows by reads, that copy is the newest file that you
     have: copy it to `F`.
   - **Where no program gave a copy or rows, and you have a file with bytes, look whether it is whole before you copy it to
     `F`**, also one that opens without an error, and one that no log was found for anywhere. SQLite copies the log into the
     file page by page, and a program that was killed in the middle of that, or a machine that lost its power, leaves a file
     that is damaged without its log. Copy the file to a new folder, under the name of `F`, with the log and the journal that
     were kept together with it as a backup, where there are any, and with no other. Open that copy with `sqlite3`, and give
     it `PRAGMA integrity_check`:
     - *It answers `ok`, or nothing but lines that step 5 of "A file that was replaced during the open" below excuses, also
       where it is asked once more for all lines, as that step says.* Of each such line tell the owner what that step says of
       it: it is no reason not to take the file. The answer says that no page is damaged, and not that no row is missing:
       where the log was lost, nothing in the file tells of the writes that were in it. So show the owner of the data how
       many rows each table has and which is the last, and, where there is a backup, how the two differ, by the `EXCEPT` of
       "Write copied rows into a backup" below in both directions. The keys show no gap where the last rows are missing: ask
       what the last key was, and name every key after the last one that the file has. The file is whole, and the next point
       is not for it, but where it is known that something cut it or wrote over it.
     - *It answers an error, or any line that is not excused there*, alone or beside others that are. The file is damaged. Do
       not copy it to `F`, and take the next point with it.
   - Where no program gave a copy or rows, and the file was emptied, cut, written over or damaged, take "Read the rows out
     of a damaged file" below before you take a backup, with that file and its log, or with the file alone where no log is its
     own. Take it with the log alone where the file is nowhere to be found and a log with bytes was at `L`. Copy the file that
     it ends with to `F`, without a log, and take the last two points here.
   - Where nothing gave rows so and you have a whole file, copy the newest to `F`: one that was renamed, or that you took out
     of a program, is newer than every backup. Where a log and a journal were kept together with it, copy them before it, to
     `L` and to `F` with `-journal` after its name, as SQLite finds them by these names alone. In this order an open between
     the two is refused. In the other it would find a sound database that lacks the last writes.
   - What was written after your file was made, or was written over, and that neither a program nor the log gave, is missing
     now. Keep each log and each file all the same.
   - Open the database again. Where you have neither rows that the owner wants nor a file, tell the owner of the data the
     same, and make a new, empty database, as is said above these steps.

## An empty file without a log

An open as `.mustExist` throws `SQLiteError.emptyFile` where the file is empty and no log with bytes is beside it, and
`SQLiteError.noFile` where no file is there and no such log. Every open by a relative path throws `SQLiteError.cannotOpen`,
which says so, where the folder that the program runs in was deleted, as one that a deployment replaced: the program is given
an absolute path once the steps are taken. The steps are for all three. A step that is taken wrong, or before its turn, can
lose rows.

An empty file is one of these, and nothing in the folder tells which:

- A database was there, and its file was emptied, or was renamed or deleted and an empty one made in its place.
- A program made the file for a database, and stopped before it had written one into it, or while it did. The open itself
  takes a file of the latter back to no bytes, by the journal beside it, which it deletes.
- Another program is making its database in the file now.

Where no file is, no database was there yet, or one was, and its file was renamed or deleted. Nothing in the folder tells that
either.

**Do not try the open again until the steps are taken**, and end each program that goes on trying it by itself and does
not have the database open, as step 1 of "A log without its database" says. `lsof` seldom shows such a program, which
has the file open for a moment at a time: look for it with `ps -ef`. A refusal can end by itself, and an open that goes
through then is no sign that the rows are safe. It is so where a program still has the database open whose file was
emptied, and writes on. Its next write makes a log, and an open is refused as `SQLiteError.logWithoutDatabase`. Once
that log is copied into the file, an open can go through. One that uses SQLite by itself writes on and copies it there,
and so does one that has the version 0.29.0 or an earlier one of this package. One with a later version before 0.33.0
writes on, and does not copy it. One with a version from 0.33.0 on writes nothing more, as its writes are refused. The
open finds what was written since. The rest may be in the memory of the program that ran before alone, which is not
ended for that. The one that came in reads "malformed" at such a row, or a long value of it with zeros in the place of a
part, with no error and with an `ok` of `PRAGMA integrity_check`: step 2 of "Write copied rows into a backup" below says
how these are found. Where the file was deleted, an open as `.madeIfMissing` is refused as long as the log has bytes,
and goes through once the running program has copied the log into the deleted file and emptied it, as one that uses
SQLite by itself can by `PRAGMA wal_checkpoint(TRUNCATE)`. A program with this package does not do so once it has found
the loss, as `db.emptyWriteAheadLog()` is refused then. The open makes a new database without a table then, in whose log
the running program reads from there on: it can answer "no such table", though the deleted file has the rows.

`L`, `F`, the three rules, and what counts as an emptied file, are those of "A log without its database" above. Where a step
here sends you to a step of that section, take it as it stands there, with what is said here for it.

**Before step 1, and before you make a folder or a file, take "See that the disk of a database is there" below**, but where
it sent you here itself, or you took it already for this loss. Where a disk is not mounted, or a network folder is not
there, no file is at the path or an empty one, and the database is whole on that disk.

1. **Find out whether a database was ever at `F`.** Ask the owner of the data, and look for a backup that has one. Where a
   file stands in the place of a folder on the way to `F`, as one at `/data/app` where `F` is `/data/app/stats.db`, leave that
   file as it is, as it can be anything's, and ask who runs the machine what it is. Where step 2 needs the folder, they move
   the file away first, and nobody else does.
   - Where the database is at another path, and the owner of the data says that it is to stay at that other one, make no
     database at `F`, and give the program that path: where the database was moved or renamed, by the steps of "Before you
     open a database that was moved" above. You are done, and do not take step 2.
   - Where no database was ever at `F`, and there is none yet, make a new, empty one, as "A log without its database" says
     above its steps, also of a folder that is missing. Where a file stands in the place of that folder, give the program
     another path instead, in a folder that who runs the machine names, and make the new one there: that path is `F` from then
     on, and the usual path of the program. You are done, and do not take step 2.
   - Where no database was ever at `F` before, and one is there by now, a second program that uses the same database, or a
     second run of the same one, can have made it in the meantime. **That a file with bytes is there now does not say so**:
     one that was emptied has bytes again once SQLite copied the log into it, as is said above, and lacks rows then. It is
     so only where the owner of the data says that no database was ever there before, no backup has one, and who runs the
     programs names the program that made this one, as a new one, and says that yours is to use the same. Then it is the
     database: move nothing, make nothing, and end no program that has it open. Start yours in its usual way. You are done,
     and do not take step 2.
   - In every other case, and where you cannot find it out, go on to step 2.

2. **Take the steps of "A log without its database", from its step 1 on**, and not the cases that stand above them, which are
   for who comes from the words of an error. The steps hold here too, though no log is at `L`: its
   step 1 has a file with bytes copied all the same, where one is at `F` by now, and `lsof 'L'` names a program only where a
   log of no bytes is there. A program can still have the log, deleted, or it was renamed with the file: steps 2 and 4 there
   look for it. A program that has the database open can also have written a log at `L` since, or another one a file at `F`,
   which the end of the first writes over. So look with `ls -l 'F' 'L'` again before you ask a program for its rows and
   before you end one, and copy those of the two that have bytes together to a new folder.

## A file that is no database

An open throws `SQLiteError.cannotOpen` with the words "file is not a database" where the file at the path has bytes and does
not begin as a database does, with a log beside it or without. Something put another file at the path, or wrote over the
database or its beginning. Or the database is at another path, and the owner of the data says that it belongs there: then
leave the file as it is, and give the program that path, where the database was moved or renamed by the steps of "Before you
open a database that was moved" above. Where the owner of the data says that no database was ever at the path, and no log
with bytes is beside the file, move the file to a new folder, with an empty log and a journal where one is there, and make a
new, empty database, as "A log without its database" says above its steps. A log with bytes is of some database all the same,
and the start that makes a database is refused beside it: tell the owner of it, and take these steps, which move it away too,
have its rows read out for the owner to see, and end in a new, empty database where they want none of them. In every other
case take these steps. One that is taken wrong, or before its turn, can lose rows.

`L`, `F`, the three rules, and what counts as an emptied file, are those of "A log without its database" above.

1. **Let no program open the database before a step says so**, by this path or by another, and see that nothing starts one by
   itself. End none that has it open, and do not look at it with `sqlite3`. Find what wrote there, such as a script, a deploy or
   a restore, and see that it does not do so again.
2. **Copy the file, the log and the journal**, which is `F` with `-journal` after its name, together into one new folder: those
   of them that are there.
3. **Move the file alone to another new folder, within its volume**, such as one beside the folder that it is in. Leave the log
   where it is.
4. **Go on from step 2 of "An empty file without a log" above**, whether or not a log is there. Two things are to be known in
   the steps to which it sends you:
   - A program that has the moved file open has a file that counts as emptied, though `/proc` shows a new name for it: something
     wrote over it in its place. It gives its rows before it ends.
   - The moved file is never the very file, and is not put back: it would be refused again. It may be the database itself with
     a damaged beginning, or its log may have every page. So where no program has it open, step 5 there has the rows read out
     of the folder of step 2 here, before a backup or a new database takes its place. Keep the file and its log also then,
     and tell the owner of the data of both.

## A file that was replaced during the open

An open throws `SQLiteError.cannotOpen` with the words "while this open was under way" where the file at the path, its log or
its `-shm` file was not the same for all of its connections. A program tells it by `failure.filesChangedDuringTheOpen`, which names each of them. Where
the words end in another reason that refused the open too, as a lock or a file that this program may not write, take these
steps first, and look at that reason once they are taken. `L`, `F` and the three rules are those of "A log without its
database" above. Find first what put, moved or deleted the file, or changed the link, and see that it does not do so again.
The disk of the database can have gone away, or another one been mounted over it, and nothing took the files then. Take step 1
of "See that the disk of a database is there" below. Where it finds that this is so, take that section to its end, in place of
the steps here. Otherwise look with `ls -l 'F'` what is there now:

- *No file is at `F`.* Take the steps of "An empty file without a log" above from its step 2 on: they hold here too. A
  file that was moved away goes back only where they say so, when every program is ended. Under a program that runs on,
  its return makes the program's reads fail, and what it writes then is lost, where it is one that goes on writing.
- *A file is there.* Take these steps, whatever the error says was met, and whoever's the log is.

1. **Keep every program out.** Let none open the database before step 6 says so, by this path or another, and see that
   nothing starts one by itself. Until step 6 move, delete and change nothing at the path, and do not open the file with
   `sqlite3`.
2. **Stop the programs that have the database open**, the file at `F` or one that was there before.
   - `sudo lsof -p <pid>` shows the files of a program that uses this database, and `sudo lsof 'L'` and `sudo lsof +L1` can
     name programs that you did not think of. Run `sudo kill -STOP <pid>` for each that has it open, and go on when
     `ps -o state= -p <pid>` prints a `T`. End one that does not have it open and may try again.
   - Compare the numbers of the file, the log, the `-shm` file and the journal, which is `F` with `-journal` after its name:
     `sudo lsof -p <pid>` has those that a program has open under `NODE`, and the disk of each under `DEVICE`. Two are the
     same only where both are. That of a program is the one at the path only where `sudo lsof` with that path names the
     program.
   - Where a link in the path was changed there are two paths, that of the file now and that of the first one. Steps 2 to 4
     are for both.
   - `sudo lsof` follows a link. Where `ls -l 'F'` shows one that was put in the place of the file itself, while a program
     had that open, a program can have the very file open and its log at another path than a program that was started since.
     Take what step 2 of "Watch the files of an open database" above says of a link at `F`, in place of the steps here.
3. **Copy everything before you end a program**, each of these into a new folder:
   - the file, the log and the journal at the path, and each file, log or journal that was at the path and has another name
     or folder now;
   - on Linux, those of each program that has one with another number, or one that is gone from the path. Take them out of
     each program apart, as "Take a deleted file out of a program on Linux" below says, and leave it stopped.
4. **End the programs that have nothing of their own**: those whose numbers are all at the path, that of the `-shm` file too.
   - None of them is a program whose file or log was emptied, cut or written over while it had it open, as by `cp` of a
     backup: "A log without its database" above says before its steps how to tell. Its numbers are those at the path, and
     yet it alone has its rows. Run `sudo kill -CONT <pid>`, and take "Have a running program give its rows" below with it
     before anything else here is ended.
   - Nor is one that has the file and the log at the path, and another `-shm` file than another program that has the same
     file and the same log open, or than the one at the path. Run `sudo kill -CONT <pid>` for each, and have each give both,
     every key and then a copy, as step 2 of "Watch the files of an open database" above says of them, before you end the
     first.
   - Leave one stopped where a program with another number has the file, the log or the `-shm` file at the path open, as its
     end can take rows from that program.
   - Where a log that is not empty, or a journal, is at the path: leave those of them stopped that have neither a log nor a
     journal open, as they could write into a mix.
   - Run `sudo kill -CONT <pid>` for all the rest of them, also for one that has the file alone open, as it can be in the
     middle of a transaction. Continue all before you end the first, as one can wait for another. Then end each by its own
     way, which can write rows that no copy has.
   - Leave every other program stopped, and copy once more what is at the path, into a new folder.
5. **Have the owner of the data say which copy is right.**
   - For each different file that you copied make new folders to look into: the file alone, with each log that you copied,
     with each journal, and with the log and the journal of its own copy. Give them their names at the path, and open the
     file with `sqlite3` in these folders alone.
   - A copy that a program wrote by `db.writeCopy(to:)` is one file more to look at, alone.
   - Show the owner the rows of each. An `ok` of `PRAGMA integrity_check` proves nothing: a mix gives it too, and a file that
     a journal has cut to no bytes. Any other answer says that the copy is wrong, but for the lines of two kinds, which a
     right copy gives too. **The check ends at 100 lines, so a hundred of these can stand before one that says that the copy
     is wrong.** Where every line that it gives is of the two kinds, ask once more, for all lines, and have only those shown
     that are of neither:

     ```sh
     sqlite3 "<the copy>" 'PRAGMA integrity_check(2147483647)' | grep -v -e '^malformed inverted index for FTS5 table' \
       -e '^fts5: ' -e '^CHECK constraint failed in' -e '^NULL value in' | head -n 20
     ```

     - *It shows a line, one like `non-TEXT value in` too, or an error.* The copy is wrong. It shows 20 lines at the most, and
       there can be more: one is enough.
     - *It shows nothing, and no error either.* Every line is of the two kinds, and the copy can be the right one: the owner
       says so by its rows, as of a copy whose check says `ok`.

     Of a copy that can be the right one, tell the owner of the lines of the two kinds all the same, and what is to be done
     about them once the database is open again. The command above shows them with the number of each, without its `-v` and
     with `sort | uniq -c` in the place of `head -n 20`:
     - One that begins with `malformed inverted index for FTS5 table` or `fts5: ` speaks of a full-text index alone, which is
       out of step with its table: a search can fail, or miss a row that the table has. Who wrote the program has it write the
       index anew, by `INSERT INTO "index" ("index") VALUES ('rebuild')` with the name of that index in both places. One that
       keeps no texts, as it was made with `content=''`, refuses that: the program empties it, and gives it every text again.
       An index that keeps its own texts, as it names no `content=`, is made anew out of these alone, and the check says `ok`
       though it lacks a row of the table whose texts it was to have: who wrote the program compares the `rowid`s of the two,
       and has it add what is missing.
     - One that begins with `CHECK constraint failed in` or `NULL value in` names a table that has a row which breaks a rule
       of that table. The row is there, with the value that it has, and a later change of it can be refused.
       `SELECT * FROM "t" WHERE NOT (<the rule>)`, with the rule as `.schema t` shows it after `CHECK`, or `WHERE "x" IS NULL`
       for the column that the line names, gives such rows. The owner says what is to stand there.
   - *Two are right, each with rows that the other lacks*, as where two programs each had a database at this path, or a file
     was put there in place of another, and the owner wants the rows of both: take "Join two databases that each have rows"
     below with the two, each with its own log. The file that it ends with is the right one.
   - *No copy of the file is right*, with a log or without, as where a page of it is damaged on its disk. A sound backup is
     not the right one then: it lacks what came after it. Nor is a copy that a program wrote, where rows can have been
     written after it. Where a running program had the file open, it gives its rows first, as step 6 says. Otherwise take
     "Read the rows out of a damaged file" below from its step 2, with the file and its own log. The file that it ends with
     is the right one, **once it was compared with each copy and each answer that a program gave**, and has the rows that it
     lacked of them: *Anything else* in step 2 of "Watch the files of an open database" above says how, from "Before you
     open the database again" on. That can have you take "Write copied rows into a backup" once more, with a program's copy.
6. **Make `F` like the right one.**
   - Move `F` to a new folder, with all that has its name and `-wal`, `-shm` or `-journal` after it.
   - End each program that is stopped still. Where the file and the log that it has open were copied, and the owner misses
     none of its rows, run `sudo kill -KILL <pid>`. That a copy of its file is damaged is no reason to: the program can be in
     the middle of a transaction, whose half-written pages are in the copies too. Any other gives its rows first: move away
     what is at the path that its file had, as you did with `F`, make an empty file there, with its folder where that is gone
     too, and no log, run `sudo kill -CONT <pid>`, take "Have a running program give its rows" below, and move away what is
     there then.
   - Copy the right one to the path from step 3 or 4, as `sqlite3` changes the folders of step 5. Where the owner chose it
     with a log or a journal, lay that there first, and otherwise none. Where a program alone gave the right rows, take the
     file that "Write copied rows into a backup" below makes of them, or its copy by `db.writeCopy(to:)` as it is. Where
     step 5 had you make a file, take that. Where the disk is at fault, put it on another, or have the disk looked at
     before. Open the database again, once it was compared with what the programs gave and the owner was told, both as is said
     above the steps of "A log without its database".
   - Keep every folder and answer, and tell the owner which have rows of the other database.

On macOS, and where `/proc/<pid>/fd` is refused to you, a program's file cannot be copied, and no step can save more than the
program gives. Its reads can fail, or give rows of the other database too. Where it had no log open, they can lack the last
writes, which are in a log of step 3 that nobody can safely join to its file. Tell the owner so, and keep that log. "Read the
rows out of a damaged file" below can give some of them out of the log alone.

## See that the disk of a database is there

A path leads to another disk while the one that belongs there is not mounted, or while a network folder is not there. What
is at the path then is what the disk below has there: a folder with nothing in it, a file or a log that a program made there
since, or one from long before, or no folder at all. An open cannot tell this from a loss. But the database is whole on its
own disk, and what you make at the path now is made on the wrong one. So take these steps before you make a folder on the
way to `F`, and before you put a file there or move one away.

`L`, `F` and the three rules are those of "A log without its database" above. That a disk belongs there is told by who runs
the machine or by a line of its own table of mounts, and never by what is or is not in the folder.

1. **See which disk the folder of `F` is on now, and which one it belongs on.** Where the folder is missing, take the
   nearest one above it that is there.
   - *Now*: `df '<folder>'` prints under `Mounted on` the folder at which its disk is mounted, and under `Filesystem` the
     disk. Where the first is `/`, the folder is on the machine's own disk, or on macOS also where it is
     `/System/Volumes/Data`. One that is gone can be named still: where `df` or `ls '<folder>'` says an error of its own,
     such as "Transport endpoint is not connected" or "Input/output error", count it as not mounted.
   - *Where it belongs*: ask who runs the machine, and look into its own table of mounts: `findmnt --fstab --evaluate`
     prints that of Linux, and `cat /etc/fstab` that of macOS, where it has one. A line there whose folder, on Linux under
     `TARGET`, is on the way to `F`, and is not `/`, names the disk that belongs there, on Linux under `SOURCE`. Of several,
     it is the one with the longest folder. **That there is no such line says nothing**: ZFS, a unit of systemd's and a
     mount by hand need none, and on macOS a disk is mounted at `/Volumes/<its name>` without one, where `diskutil list`
     names every disk that is connected, also one that is not mounted. Then who runs the machine says which disk it is, also
     where it is that of `/`.
   - The right disk is mounted where the folder and the disk are the same in both. Where the folder is and the disk is not,
     as the table can name a disk by its label, who runs the machine says whether the two are one, before a program is
     ended.
   - Ask too whether the disk was away for a time and is back, and whether another machine had it meanwhile, or has the
     network folder too, with a program that wrote into the database. Where such a program has it open still, it counts in
     every step, here and in the section that sent you, as one with another `-shm` file, whatever the numbers say: its work
     stops too, and it gives its rows before it ends. `lsof` on its own machine alone names it.

   Then take the one of these that is so:
   - *The disk that belongs there is mounted there, by such a line or by the word of who runs the machine, and nobody knows
     of a time in which it was not.* Go back to the step that sent you here. You need not come here again for this loss.
   - *Another disk is there than the one that belongs there, or that one is not mounted.* Go on to step 2.
   - *It was away, and is mounted there again.* What the path had meanwhile is hidden below the disk now. Look first what is
     at `F`.
     - No file, an empty one, one that counts as emptied, as "A log without its database" above says before its steps, or one
       that was put there in place of the database, as somebody says, or as an error or a program said and nobody can deny:
       the database was lost on this disk, which is here. A program that ran on meanwhile is shown with the paths of its file
       and its log without the beginning, as `/app.db`, which is no new name of either. Tell the owner of the data that
       something can be hidden below the disk, and go back to the step that sent you here.
     - Any other file, also one into which a program on another machine wrote: take step 1 of "A log without its database"
       first. Then end by `sudo kill -KILL <pid>`, for the reason in step 3, each program that was started while the disk was
       away, as `ps -o lstart= -p <pid>` tells, and that `sudo lsof -p <pid>` shows with the file, but neither
       `sudo lsof 'F'` nor `sudo lsof +L1` names: it made a database below the disk, and what it wrote stays there. Ask who
       runs the machine to look below the disk, as on Linux in a second place at which they mount the folder above by
       `sudo mount --bind`, copy what has bytes there together into one new folder, then move the files themselves to a
       further one, and unmount that second place again. Then take step 3 with each other program that has the database open,
       also with one that `sudo lsof 'F'` names, and step 5.
   - *Nobody can say which disk belongs there, and the table has no such line.* Tell the owner of the data so, and that the
     database can be whole on a disk that is not there. Go back to the step that sent you.
2. **Save what is at the path now, before the disk is mounted.** The mount hides it, and does not delete it. A program that
   makes a database where none is can have made one there, with rows that are in no other file.
   - Take step 1 of "A log without its database" above, which finds the programs that have the database open, keeps every
     other one out, and copies the log. Then come back here.
   - Of the programs that it found, `sudo lsof 'F'` and `sudo lsof 'L'` name those that opened what is at the path now. Stop
     what gives work to those that use this database, and end them by their own way or by `sudo kill <pid>`, through the
     supervisor where they have one: what they wrote stays in these files. Go on only when both commands name none of these.
   - **Each other one has had the database open since before the disk went away, and can be the only one that has the last
     writes. Do not end it before step 3 says so.** Only `sudo lsof -p <pid>`, given for every program that uses this
     database, finds it, and can show its files without the beginning of their path. `sudo lsof 'F'` and `sudo lsof 'L'` do
     not name it, and say an error where nothing is at the path. Nor does `sudo lsof +L1`, but where its file or its log was
     deleted on its own disk too.
   - Where the file, the log or the journal at the path has bytes, copy those that have together into one new folder, best
     on another disk again. Its path may not lead through the folder at which the disk is to be mounted: the mount would
     hide the copy too. Where another disk was mounted over the right one, leave the files as they are: they can be that
     disk's own, of another program, which is not ended here. Tell who runs that disk that a program of this database can
     have written into them. Otherwise, once `sudo lsof 'F'` and `sudo lsof 'L'` name no program, move the files themselves
     to a further new folder: a program that starts while the disk is away again would take them for the database. Tell the
     owner of the data of them, and that the database on its own disk does not have their rows.
3. **Have each program that has had the database open since before give its rows, and then end it**, before the disk is
   mounted. Where there is none, go on to step 4. Stop first what gives these programs work, as what they write after they
   gave their rows can be lost. **End each by `sudo kill -KILL <pid>` alone, also where another section says another way**,
   and see that no supervisor starts it again: by its own way it can delete the log at the path, which is that of another
   database now. Its own log stays on its own disk.
   - One of which `sudo lsof -p <pid>` shows the file and no log has read nothing and written nothing. End it.
   - Where `sudo lsof +L1` names its file or its log, take that out by "Take a deleted file out of a program on Linux"
     below, and let the program run on by `sudo kill -CONT <pid>`, before the next point.
   - With every other one take "Have a running program give its rows" below, which also ends it. Its file counts as one that
     was renamed, as it is whole on its own disk. It counts as one that was emptied where its reads fail with a disk I/O
     error, as the disk was pulled out, or where nobody can say that nothing else wrote to the file or its log since, here or
     on another machine. A copy that it is asked for there goes to a new folder as that of step 2, on another disk.
   - Go on only when each is ended, and `sudo lsof -p <pid>` shows nothing of the database for it any more. `sudo lsof 'F'`
     does not name it, whether it runs or not.
4. **Have who runs the machine put the right disk there**, by their own way. Where it is in the table of Linux that is
   `sudo mount '<TARGET>'`, and on macOS `diskutil mount '<its name>'`. Where another disk was mounted over it, that one is
   unmounted instead, once who runs it has ended what uses it. Then give the `df` of step 1 once more, and go on only when
   it prints the folder at which that disk belongs, and who runs the machine says that the disk is the right one. macOS
   mounts a disk under another name, as `/Volumes/data 1`, where a folder stands at its own.

   Where the disk cannot be mounted, the database is on it alone. Tell the owner of the data so, and make nothing at the
   path until they say that the database is to go on without that disk. Then go back to the step that sent you, with what
   the programs gave.
5. **Look with `ls -l` what is at `F` and at `L` now, and at `F` with `-journal` after it.** No program opens the database
   before this step says so.
   - *No file is at `F`, or an empty one.* The database was lost on its own disk too. Take the steps of "A log without its
     database" above from its first on where a log with bytes is at `L`, and otherwise those of "An empty file without a
     log" above. What the programs gave in step 3 is what a program gave there. Of what you saved in step 2 tell the owner
     again.
   - *A file with bytes is at `F`.* It is the database, and the log at `L` and the journal are its own, where they are
     there, as they were on this disk together. Where a step of another section asks whether a program was shown to have the
     file and the log open together, count it as so, and do not take "See whose a log is" for these two. Copy nothing to
     `F`, and move nothing away from there, but where one of the next points says so. Take each of them that is so, in this
     order. Where one sends you to step 5 of "A log without its database", leave out its last point: the database is opened
     once, below these points.
     - *A program gave rows in step 3.* The disk can lack its last writes. Copy the file, the log and the journal together
       to a new folder, open that copy with `sqlite3`, and compare it with the copy that the program gave, or with a
       database of the rows alone, as step 1 of "Write copied rows into a backup" below makes it: by the statements of step
       2 of "See whose a log is" below, with the program's in the place of `"alone"`. The first of the two then gives the
       rows that the program's lacks, and the second those that `F` lacks. A row that has another value in the two counts as
       one that both lack. Where `F` lacks none, the disk has everything. Where it does, show the owner these rows. Where
       `F` alone lacks some, take the steps 3 and 5 of "A log without its database" with what the program gave. Where both
       do, as where another machine wrote into a network folder meanwhile, take "Join two databases that each have rows"
       below with the two, and then the steps 3 and 5 of "A log without its database" with the file that it ends with.
     - *You saved files that the path had meanwhile.* Open a second copy of them with `sqlite3`, and show the owner the
       rows. Where it is a log alone, or one beside an empty file, take step 2 of "Read the rows out of a damaged file"
       below with it instead, but for its last point, which begins with "Where there is a backup": the `rows.db` that you
       have before it holds the rows. A log alone can lack rows which nobody deleted, so take step 3 there too, which has
       you tell the owner what is missing. Where the owner wants rows of it, take "Join two databases that each have rows"
       with it, or with that `rows.db`, and with what is at `F` and at `L`, and then the steps 3 and 5 of "A log without its
       database" with the file that it ends with: they move the journal and what is at `F` and at `L` away first.
     - *Nobody can say whether a program that uses the database ran on while the disk was away and has ended since.* Tell
       the owner that what it wrote after that can be missing, and have them look at the last rows, in a copy of the file,
       the log and the journal in a new folder.

     Then open the database again, once the owner was told, as is said above the steps of "A log without its database". You
     are done, and take no step of the section that sent you here. **Nothing was lost only where the owner and who runs the
     programs say that none that uses the database ran on while the disk was away, or where what it gave is in the database
     now.** Have the owner see that the last rows are there, and keep every copy until then.

## Take a deleted file out of a program on Linux

A file that was deleted is still there as long as a program has it open, and `/proc` leads to it. Take what you need in one
go, the file, its log or both, while the programs are stopped. Then go back to the step that sent you, which says whether the
programs are ended or run on.

1. Run `sudo kill -STOP <pid>` for every program that has the file or the log open. The stop is not there at once: go on only
   when `grep State /proc/<pid>/status` says `T (stopped)` for each of them. From then on none of them writes.
2. Find the number of the file in `sudo ls -l /proc/<pid>/fd` of each of them. A deleted file is shown there with `(deleted)`
   after the path it had, which is a new one in place of `F` or `L` where it was renamed first. Of several numbers of one
   file, which have the same `DEVICE` and the same `NODE` in `sudo lsof -p <pid>`, take any one. Those of which one of the
   two is another are another file or log, also under the same name: take out each.
3. Look at its owner and its permissions with `sudo ls -lL /proc/<pid>/fd/<number>`, and write them down.
4. Make one new folder for all that you take out here, and a further one for each different file or log of the same name. Run
   `sudo cp /proc/<pid>/fd/<number> <new folder>/<name>`, with the name of `F` for the file, the name of `L` for the log, and
   for a journal that of `F` with `-journal` after it.
5. Compare each copy, also a log alone, with `sudo cmp /proc/<pid>/fd/<number> <new folder>/<name>`, which prints nothing
   where the two are the same. The originals may be gone with the programs. Where a program took its files out by itself and
   has ended, begin after this: no program is there to stop, to compare with or to continue.

   **Then see that the last rows are in what you took out, while the programs are stopped still**, as the wrong file, or the
   log of another one, is copied just as well. Copy the file with its log, also one that was not deleted, from where it is
   now, to a further new folder, as `sqlite3` changes the folder in which it opens one, open that copy with it, and have the
   owner of the data look at the last rows. Where you took out several, look at each file with each log of the same program:
   the pair in which the owner misses none is the one that belongs together. Where they miss none in several, compare these
   by the statements in step 2 of "See whose a log is" below: where no row differs any of them will do, and otherwise the
   owner says which has the right rows. To a log alone copy the file from where it is now. Where you cannot, or where that
   was emptied, cut or written over, there is nothing to look at, and the program gives the rows. Where a row is missing in
   all, look for a further number in the list of each program that uses the database. Where there is none, a program can have
   the row in its memory alone, as of a file that was written over before it was deleted. Its file counts as one that was
   written over from then on, also in the step that sent you: run `sudo kill -CONT <pid>` for each, and take "Have a running
   program give its rows" below. End none before the owner has said that they go on without what is missing then.

## Have a running program give its rows

Take these steps with each program that has the database open, and keep the answers in files elsewhere. One that cannot give
its rows runs on as long as there is a chance that it will. Without one, end it: what no backup has
of its rows can then be in its file and its log alone, out of which "Read the rows out of a damaged file" below takes them.

**Find out first what happened to its file and its log**, as "A log without its database" above says before its steps and in
the two points of its step 2 that begin with "Look what happened". That says when a program that can call `db.writeCopy(to:)`
of this package is asked for a copy. It may have written one by itself, as "Watch the files of an open database" above says,
and then it told where.

- *Neither was emptied, cut or written over, no program with another `-shm` file wrote into the log, no other file was at
  the path while the log was beside it, and neither the log nor the `-shm` file was lost while the file was at its path*, by
  what people know and by each message of the program, as the case *One copy has everything* in step 2 of "Watch the files of an
  open database" above reads them. *Nor did a program open the file under the name or in the folder that it has now*, as the last
  point of that case says. The copy gives all rows, in one new file, and stands in the place of
  all the steps below. What the program wrote after its own copy is not in that: have it write another, to a new path, where it has.
- *One of these is so, or nobody can say.* **Ask for no copy before step 8 has you do so, not to see whether one can be made
  either**: the connection that writes it lets go of the rows in its memory first, and they can be in no other place. It
  keeps them only where it finds that the file is too short for a copy, and one that was written over or filled again can
  have its length. Take all the steps below. What they say of a file that was written over holds also where another file was
  at the path while the log was beside it: a program that opened that one can have marked the log as written, and what this
  program reads since can be an older row of its own file, with no error. It holds as well where the log or the `-shm` file
  was lost while the file was at its path, also where the file was deleted or renamed since, and where a program opened the
  file under its new name: that program can have changed or deleted rows in the file, which this program has in its memory
  alone. A copy that the program wrote by itself before is one answer more. It is enough alone only where it is whole, was
  made while the file was empty still, and nothing was written after it.

This holds for each copy:

- Look at it in a new folder: copy it there, open that with `sqlite3`, and have the owner of the data say whether a row is
  missing, by the keys or the counts of all rows and not by the newest alone. An `ok` of `PRAGMA integrity_check` proves
  nothing alone. Where the program had met the log or the `-shm` file of another database beside its file, the copy can have
  rows of both. Where the log or the `-shm` file was deleted under the program, and another one has opened the path since,
  the copy can lack what that one wrote, also where it has ended.
- Where the file was written over, or was emptied or cut and has bytes again since, the copy can have what those bytes say
  in place of the program's own rows, lack rows, or hold a wrong long value, each without an error. Show the owner how it
  differs from the backup, by the `EXCEPT` of "Write copied rows into a backup" below.
- Where the call throws, for a page that is gone or a read that fails, or the copy has rows of another database, it is of no
  use: take the steps below for this program.
- Where none of the steps below is to be taken as well, write down the owner and the permissions of the program's files,
  where the third rule asks for them, end the program, and go back to the step that sent you. The copy is a whole file: put
  no log beside it.

A program that has the file open and not the log has read nothing yet. Where the file was emptied, end it, and ask it for no
rows, as its first statement can delete the log. Where the file was deleted, it has all of it, and may be the last that has.
Copy the log first, where there is one. Where nothing is at `F`, make an empty file there with `touch 'F'`, as its reads fail
without one. Then ask it for its rows as any other.

1. **Begin a transaction that writes, before the first read.** A read outside of one may be refused now, or delete the
   log. With this package it is `db.readToRescueRowsByTheWriter`, of which nothing is kept whatever its body does. It
   goes by another connection than `db.readToRescueRows`, and each of the two can have in its memory what the other
   lacks: step 6 asks the readers. **A program with a version of this package before 0.33.0 has neither call: it takes
   `db.write` for the first and `db.read` for the second, in each step below.** A `write` in which a read failed throws
   at its end there, so it catches the error outside of the call. And in step 7, where the `write` changes something,
   its body catches the error of each read, keeps each row outside of itself as it comes, and throws at its end, as the
   change is committed else. A program without this package that takes SQL is given `PRAGMA cache_size = 1000000`, so
   that a read that fails takes the place of no page that is still there, and then `BEGIN IMMEDIATE`. It holds off what
   other connections would write, also a program that writes by itself. Change nothing in it before step 7.
2. **Copy out the definitions**: the answers of `SELECT "sql" FROM sqlite_schema`, `PRAGMA user_version`, `PRAGMA encoding`
   and `PRAGMA page_size`.
3. **Read the rows, each as a statement that writes it again.** This reads the row 1000 of a table `"t"` with the key `"id"`
   and one more column:

   ```sql
   SELECT 'INSERT OR REPLACE INTO "t" ("id", "name") VALUES ('
     || CASE typeof("id") WHEN 'text' THEN 'CAST(X''' || hex("id") || ''' AS TEXT)' ELSE quote("id") END || ', '
     || CASE typeof("name") WHEN 'text' THEN 'CAST(X''' || hex("name") || ''' AS TEXT)' ELSE quote("name") END
     || ');'
   FROM "t" WHERE "id" = 1000;
   ```

   Write every column so, the key among them: `quote` alone changes a text with a line's end or a control character in it.
   The interactive `sqlite3` of SQLite 3.55.0 cuts each value at 300 characters and prints boxes, into an `.output` file too:
   give it `.mode batch` first, or `.mode list` in an older one.
   - Where the file was deleted or renamed, no other file was at the path since, neither the log nor the `-shm` file was lost
     before it, and no program opened the file under its new name, the program has all of it: leave the `WHERE` out, read
     each table whole, and go on to step 8.
   - Where programs with different `-shm` files wrote into one log, read one key at a time as well.
   - Where the file or its log was emptied, cut or written over, it has only the pages in the log and in its memory, and a
     read of a whole table fails at the first that is missing, or gives there what was written over it, or zeros in a long
     value, with no error. Read one key at a time, or a few where they are too many, and then each key of a read that failed
     alone.
   - The error does not name the key, so have the program print it before each read, as `SELECT '-- 1000';` does. Where the
     program takes a text alone for an answer, as with `[String]` in this package, a number is refused: write
     `CAST(max("id") AS TEXT)`, and read the version with `SELECT CAST("user_version" AS TEXT) FROM pragma_user_version`.
     For the `page_size` it is the same.
   - After a disk I/O error SQLite has ended the transaction: give `BEGIN IMMEDIATE` again before the next read. After any
     other error it is still open.
   - With this package read each key in a `db.readToRescueRowsByTheWriter` of its own, from the highest key down.
4. **Of a file or a log that was emptied, cut or written over, of a log that programs with different `-shm` files wrote into,
   and in each other case but that of a file whose tables step 3 has you read whole, read every key that there can be.** To
   learn those of the backup, open a copy of it in a new folder with `sqlite3`. Read the tables with the fewest rows first,
   and in each the keys that the backup lacks before the others: what is read takes the place of other rows in the memory of
   the connection.
   - In a table with an INTEGER PRIMARY KEY, read each number from `SELECT max("id") FROM "t"` down to the `min`, which can
     be below 0, and each key of the backup. Where one of the two fails, or the last key that anybody knows of, also one
     that another program confirmed, is past it, as it can be that of the file that was copied over yours, begin or end past
     that key, by a thousand or more, and tell the owner of the data where.
   - In a table with another key, read by number first in the same way, with `"rowid"` in the `WHERE`, the `max` and the
     `min`: that gives the new rows too. Then read each key of the backup that no row came with by the key itself, as
     `WHERE "code" = 'k050'`.
   - Read a table WITHOUT ROWID by its own key alone, those of the backup and those that anybody knows of. There `"rowid"`
     can give no row and no error.
5. **Note the keys that gave no row, and those that gave zeros in the place of a part of a long value.** The program can have
   that part in its memory, and SQLite reads it from the file all the same: step 7 has it read from the memory.
   `grep '0\{200\}'` prints these statements out of the answers, and `grep '0\{120\}'` where the pages have 512 bytes. A blob
   can have such zeros by right, and is asked for again too. **Of a file that was written over, note also each key whose row
   has more bytes than one page holds of it, whatever it gave**: what was written over a part of it stands in the answer in
   place of that part, with no error and no zeros. By the `PRAGMA page_size` of step 2 that is 35 bytes less than a page, and
   in a table WITHOUT ROWID `(page - 12) * 64 / 255 - 23` without what comes after the point: 4061 and 1002 for the usual
   pages of 4096, and 477 and 102 for the smallest, of 512. A read that failed says nothing of its row. `.recover`, which the
   error can name, reads the files and not the memory of this program: it is for the time after its end. Where a read by the
   table's own key gave no row and no error, the row was deleted, or the file was written over and what stands there now lacks
   it: after steps 6 and 7 ask the owner of the data which.
6. **With this package, ask each of the four readers too, and not before each key was read by the connection that
   writes.** A program that mostly reads has its rows in their memory, and not in that of the connection that writes.
   This is for each program that the second point before these steps sends here: also where the log or the `-shm` file
   was lost while the file was at its path.
   - End the program's own reads first, as a reader that another read holds cannot be asked. Then give the statement of each
     key of step 5 to `askEachReader` of "Watch the files of an open database" above, one call after the other. The last
     point of this step says when every other key is asked for too, after these. Write the key as a line of its own before
     each answer, after `--`, as a line that begins with `-- a reader failed` or `-- not all readers` names none.
   - Where the answer has a line that begins with `-- not all readers`, the row can be missing in it, or an answer that
     differs. Once for each key is enough only where it has none, as all four were asked then. There are two such lines:
     - `-- not all readers were asked at once` tells of a reader whose read did not begin within a second, as another read
       held it, or as it waited for a lock of another program.
     - `-- not all readers are known to be asked` tells of calls that failed before their read began: the call was cancelled,
       the database was closed, a lock was met, or the reader lacks the first page of the file. A reader that lacks that
       page gives no row at all, whatever it has in its memory, and no call says which one it met.

     With either line do the same. End the other reads, where any is still under way, and ask for this key again until an
     answer has neither line, or until you have asked ten times in all, the first call among them. Do not stop because a row
     came: another reader can have another one. Keep each different answer, and go on to the next key. The line can stay
     however often you ask, as where two of them lack the first page, or where one is held for good. That a reader which can
     give the row was met by none of ten calls is unlikely, and not proven: tell the owner so where a row is missing still
     after step 7. Tell them too which keys gave a row and had such a line in each answer, as a newer one can be in the
     reader that was not asked.
   - A line that begins with `--` is no row, and `sqlite3` takes it for a comment. A row counts also beside a line
     `-- a reader failed`, as another reader gave it. A key with such a line and no row is one whose read failed, also
     where the connection that writes gave no row and no error.
   - A program without `askEachReader` is given each of these keys in a `db.readToRescueRows` of its own, round after
     round, each round those that are still missing and in another order. Reads that come one after another can all meet
     the same reader: once ten rounds gave nothing, while other readers had 1299 of the rows. So have it begin many of
     them at once where it can, and go on until none is missing or fifty rounds in a row gave no new answer. Even that
     does not prove that all four were asked: tell the owner so where a row is missing still.
   - Where the program also changes rows, or you do not know that it only adds them, or programs with different `-shm`
     files wrote into one log, read every key of step 4 so, those past the last one too, **but those of step 5 before
     all others**: what a reader reads takes the place of other rows in its memory. Where ten calls for each of these
     take more than an hour in all, ask for each once, and tell the owner for which keys that was so. Keep each
     different answer: a row that the connection that writes gave can be the older one of the file that was copied over
     yours, and of programs with different `-shm` files the one can be a row of this program and the other one of the
     other program under the same key. Keep these answers in a file of their own, as a statement replaces the row that
     has its key: step 8 says what becomes of them.
7. **Read each key of step 5 once more, when all else of this program is read, whatever step 6 gave for it.** A long value that
   is in its memory alone is read from there only once the transaction has changed something. So a row of a reader takes no key
   off: it can be the older, shorter one of the file that was copied over yours, while the connection that writes has the newer
   one, of which its first read failed.
   - Before it, tell the owner of the data the highest and the lowest key that you asked for in each table, and which keys
     gave no row, and ask whether there can be others. Wait for the answer, with the program running, and take the steps 3
     to 6 for each key that they name: it can be that the program answers no read at all after this step.
   - Give `BEGIN IMMEDIATE`, which is refused where a transaction is still open, and that does no harm, then
     `PRAGMA user_version = 0`, and then the reads. Give no `ROLLBACK`: after it the program can answer "file is not a
     database" to everything.
   - **Read first the keys for which the connection that writes gave an `INSERT` in the steps 3 to 5, then those whose
     read failed there, and at the end those of which it said, without an error, that there is no row.** In each of the
     first two parts begin with the keys that step 6 gave no row for. A read that fails with a disk I/O error ends the
     transaction, and a new one can begin only where the first page of the file can still be read: what stands behind such
     a key can be lost.
   - After a disk I/O error give `BEGIN IMMEDIATE` and `PRAGMA user_version = 0` again, and go on with the keys after the
     one that failed. Ask for none a second time in this step. Where the `BEGIN IMMEDIATE` is refused, though no other
     program holds a lock, none of the keys that are left can be asked: write them down as not asked, and tell the owner
     which they are.
   - With this package it is one `db.readToRescueRowsByTheWriter` for all these keys. Its body sets that `user_version`
     first, catches the error of each read, and keeps each row outside of itself as it comes. A read that throws
     `SQLiteError.rolledBack` was not made, as the one before it had ended the transaction: the body ends there, and a
     new call, which sets `user_version` first as well, goes on with this key and those after it. Where that call throws
     before its first read, it is as with a `BEGIN IMMEDIATE` that is refused. Where the program has no way to do all of
     this in one call, leave this step out and tell the owner so. **Never give it the `PRAGMA` in a call of its
     own, without the reads.** With `db.readToRescueRowsByTheWriter` that change is rolled back as the call ends, and the
     first page of the file goes out of the memory of the connection with it: the reads of a later call have no change
     before them, and can all fail with "file is not a database". With the `db.write` of a version before 0.33.0 the
     change would be committed.
8. **Put the answers together, those of step 7 last.** First list each key that you asked for and that has no `INSERT` in
   any answer, as an error does not always name its key: these are missing. The last statement for a key is the one whose
   row stays: run before the others, a good answer of step 7 is replaced by the one with zeros, without a word. Take each
   line out that neither begins with `--` nor is one that begins with `INSERT` and ends in `);`, as an error that the
   program printed: `sqlite3` takes such a line and the next one for one statement, and writes neither. Compare the answers
   for each key: **where two differ by more than such zeros, those in the file of step 6 too, run none of them, and show the
   owner of the data each**, who says which row stays. Where they say that both hold, as two programs gave one key to a row
   each, write that of this program into the database of the rows alone. Which one that is shows by what each program
   confirmed to its users, or the owner knows it; where nobody can say, keep both, each in a database of the rows alone of
   its own. Otherwise see that the other one is in another copy or answer, such as the copy of `F` and `L`: where it is in
   none, make a second database of the rows alone for it. The step that joins them gives one of the two a new key. Of a key
   that step 5 has noted, show the answer of step 7 first, and tell them that each can be the older row of the file that was
   copied over yours, and each but that of step 7 have a part of another row in it. Where only step 6 gave a row, run that
   one, and tell the owner that it can be an older one: the connection that writes can have had a newer one, of which each
   read failed.

   **Then ask the owner which rows are missing in all that the program gave, or have zeros still**, by a database of the
   rows alone as step 1 of "Write copied rows into a backup" below makes it, without the rows that differ. **Name to them
   also each missing key that the backup has, and ask whether its row was changed or deleted since the backup**: the
   backup has only the older row, and no comparison tells of a newer one. Look for these keys in what the programs told
   and confirmed, too. A newer row that is known so and stands in no file is written into the database of the rows alone,
   once the owner has said that it holds. Of a file that was written over, show them too each row for which every answer
   is what the backup has: it can have been changed since the backup, and the older one be what stands in the file now,
   with no error and in no comparison. Ask them now too what step 2 there begins with, which programs wrote. Leave the
   program running until they have answered, however long that is, as what it still has can be asked for only while it
   runs. Ask it for each row that they name and that you have not asked for yet, as in the steps 3 to 6 and then 7. Where
   it answers "file is not a database" to each by now, it gives nothing more. Where you were to ask for no copy before
   this step, have it write one after that, and not earlier, to a new path. A program that takes SQL has the transaction
   of step 1 or of step 7 open still, and SQLite makes no copy inside one: give it `ROLLBACK;` first, which you were not
   to give before, as nothing is read after it but this copy, and then `VACUUM INTO '<new path>';`. Such a copy takes the
   place of no row that you read: where it has another value for one, show the owner both. Where it has no way to, or that
   fails, or gives without an error no more than the backup has, the rows that you read are all that it gives.

   **Where the file or the log was emptied, cut or written over, look for more rows in the log, before you count one as
   lost**, also where the owner misses none, as nobody may know of one. The last rows can stand in the log and in no answer:
   once another program has written, this one lets go of all that its memory has of the database, and where the first page of
   the file is gone too, each of its reads says "file is not a database", also of a row that the log has whole.
   - Copy the file at `F` and the log at `L` together to one new folder, while the program runs and its work stands still.
     Where the log was deleted, take the one that you took out of the program in place of that at `L`. Where the program has
     ended by itself, the case *There are `.sql` files* of "Watch the files of an open database" above has you do all this:
     do it once.
   - **End no program for this: it runs on, with its work stopped, until the owner has answered and the words "Then end the
     program" below come.** What its memory alone has is gone with its end. Then take "Read the rows out of a damaged file"
     below with that copy. Where that section asks that no program has the database open, it asks it here of the copy alone,
     which none has open. None of its steps with the copy opens or changes `F` or `L`. Leave out what it says of putting a
     file at `F`, and come back here with the file with which it ends. That one does not go to `F`: it is one answer more.
   - Show the owner each row in it whose key no answer has, and each that has other values than an answer has under the same
     key. Such a row can be an older one, or one that was deleted since. Write those that they want into the database of the
     rows alone.

   **Then end the program**, unless the step that sent you here says only to go this far: go back to that one then, which says
   when it is ended. What it writes after your reads is lost. Where you took a deleted log out of it before, do not end it
   yet: take that log out once more, in the same way and to another new folder, as the program may have written since, and
   then run `sudo kill -KILL <pid>`, but leave it stopped where that step says only to go this far. Otherwise end it by its
   own way or by `sudo kill <pid>`. Then write the rows that the owner chose into the database of the rows alone, and go on
   after step 1 of "Write copied rows into a backup" with it.

## See whose a log is

Nothing in a log names its database. SQLite reads a file with the log of another database without an error, and gives the
rows of that one: all of them, or a mix of a few with the file's own, as the log has only those pages that were written
since the other database last copied its log into its file. In such a mix `PRAGMA integrity_check` says `ok`, and the keys
can go on without a gap and further than those of the file alone. So neither the check, nor the keys, nor a count tells
whose the log is. The rows do, each compared whole.

1. **Make two databases, one of the file with the log, and one of the file alone.** Copy the file together with the log to
   one new folder, under the names of `F` and of `L`, and the file alone to another, each without a journal. Open each with
   `sqlite3`, and give it `PRAGMA integrity_check`. An error, or a refusal, counts as an answer other than `ok`. The log of
   the first copy is gone once `sqlite3` has ended. That is as it should be: `sqlite3` wrote what it read of the log into the
   file of that copy, and the log from which you made the copy is where it was.

   **Where the file alone says `ok`, and the file with the log does not, the log does not fit this file**, whatever it brings.
   The file is a copy whose pages stand elsewhere, as `VACUUM INTO` writes one, or the log is another database's, or it is the
   file's own and a page is damaged in it, as by faulty memory. Nothing here tells which, so do not say yet that it is
   another's. Do not compare the two, never put them at `F` together, and go on to step 4.

   Where the file alone does not say `ok`, do step 2 of "Read the rows out of a damaged file" below with a new copy of each
   of the two, and compare the `rows.db` of the one with that of the other.
2. **Compare every table in both directions.** Open the database of the file with the log, `ATTACH` the one of the file
   alone as `"alone"`, and give both statements for each table that is in both. Of a table that is in one of them alone,
   take every row. Of a `lost_and_found` that `.recover` made, name every column but `pgno` in place of the `*`: it is the
   page on which the row stood, and the file's own log can have moved a row to another.

   ```sql
   SELECT * FROM "main"."t" EXCEPT SELECT * FROM "alone"."t"; -- what the log brings
   SELECT * FROM "alone"."t" EXCEPT SELECT * FROM "main"."t"; -- what the log takes away, or changes
   ```

   **Of a table without any key count the rows too**, as both statements show equal rows as one, and say nothing where the log
   brings one more of them or takes one away. With the columns `"a"` and `"b"` for all that it has, put
   `"a", "b", count(*)` in the place of each `*`, and `GROUP BY "a", "b"` after each `"t"`. Show the owner the two numbers.

3. **Show the owner of the data each row that differs, before anybody says whose the log is.**
   - *The log is the file's own* where they know every row that it brings as one of this database, and every row that it
     takes away or changes as one that was deleted or changed by the writes that this log has. None of these may be a row,
     or a value, that a program wrote to the file since. That the file has such ones besides, which the log leaves as they
     are, says nothing against it.
   - *It is another database's, or fits the file no longer,* where one row that it brings is of another one, or one that it
     takes away was never deleted. Then never put the two together, also where most of what it brings looks right. Its rows
     can be of this database all the same, as where a program wrote to the file without its log: step 4 has them read out and
     added.
   - Where they cannot tell, count it as another database's.
   - *It has bytes, and brings nothing and takes nothing away.* Then the file has its rows already, or the log does not fit
     the file, and its pages are read by nobody: the check says `ok` in both cases. Read the rows of the log alone, as step
     4 says. Where the file has each of them, or the owner says that those it lacks were deleted, go on with the file alone.
     Otherwise the log does not fit it: go on to step 4.
   - Where the file alone gives no row, there is nothing to compare: show them the rows of the two. These are all there are,
     and they say whether they want them. The log counts as the file's own where they do.

   **Write down what the owner says of each row, beside the row as you showed it.** It holds in every later step, here and
   in the sections to which you are sent: where one asks the same of the same row, with the same values, take that answer,
   and do not ask again. That a row is of this database does not say yet whether it is to stay, or which of two values
   holds: where a step needs that, ask for that alone.

   Keep the log, and tell the owner of it and of its rows, whosever it is. Where it is the file's own, go back to the step
   that sent you here.
4. **Where it is not the file's own, or does not fit the file, look for one that is and does.** It has the last writes, and
   can have been moved or renamed: a file with `-wal` in its name, but for your own copies, in the folder where the file was
   before, in that of `F` and in those around them. Take the steps 1 to 3 with each that you find. Where none is the file's
   own, do these in turn:
   - *Read the rows of the log alone*: take step 2 of "Read the rows out of a damaged file" below as for a file that is lost,
     but for its last point, which begins with "Where there is a backup", with a `sqlite3` that has `.recover`, as is said
     above those steps. Where it needs the definitions of the tables, or the numbers of `PRAGMA user_version` and
     `PRAGMA application_id`, take them from the file that you compared the log with. Take the point on indexes there too,
     also where `rows.db` has its tables and no row, and no command said an error: a page of the log can be damaged whose rows
     an index has still. Then come back here with its `rows.db`, and show the owner those of its rows that you have not shown
     them yet.
   - *Where they are of this database, add them to a copy of this file*: take the steps 2 and 3 of "Write copied rows into a
     backup" below, with this file alone as the backup, and with `rows.db` as the database of its step 1. Then come back here
     with the file that you have by then, which has the rows of the log in it. Where this file alone is damaged, take the
     whole of "Read the rows out of a damaged file" with it first, and the file with which that ends in its place. Where one
     of the rows is of another database, add none.
   - *Tell the owner* that each row after the last one that you have can be missing, that a row which the last writes deleted
     can be there still, and that a change made between a copy and the beginning of the log is missing, which nothing shows.
     Then go back to the step that sent you here, with the file that you have by now and without a log.

## Read the rows out of a damaged file

This is for a file that something emptied, cut, wrote over or damaged, with the log that stood beside it, and for a log whose
file is lost, **once no program has the database open**. One that has it open gives its rows first, as "Have a running program
give its rows" above says. **But where a step of another section sent you here with a copy, and has not had you end a program
that runs, end none and stop none for this section**: it runs on, as that step left it, until a step there ends it. It is
enough then that no program has the copy open. The file and the log can hold every row still, also where an open refuses the
file.

`L`, `F`, the three rules, and what the owner of the data is told before the database is opened again, are those of "A log
without its database" above. **Where a step of another section sent you here**, it says with which file and log you begin,
and you go back to it with the file that you end with. **Where the words of an error sent you here**, nothing is kept yet,
and there is no such step:

- Before the steps below, take step 1 of "A log without its database", which finds the programs that have the database open,
  keeps every other one out, and copies the log. Where a program has it open, do not go on here, but take "Watch the files
  of an open database" above, from its step 1. Find what damaged the file too. Where nobody finds it, the disk can be at
  fault: have it looked at before the new file is put on it, or put that on another one. Where you can do neither, tell the
  owner so before the database is opened again. Then copy the file at `F` and the log at `L` together into one new folder.
  The steps below take their copies from there.
- After the steps below, take step 3 there, and of its step 5 the first point, which moves away what is at `F` and at `L`.
  The old log is not to stay at `L`: SQLite would read it as that of the new file, and damage that. Then copy the file that
  you ended with to `F`, and take the last two points of that step 5, of which the last opens the database again.

Never do it at `F`. The program `sqlite3` writes into the file that it opens, and deletes the log at its end. So each step
below begins with a new copy of the folder in which the file and its log are kept together: under the names of `F` and of
`L`, and without a journal. The steps write `copy/app.db` for the file in that copy.

`sqlite3` is SQLite's own command-line program: that of this package, by the command under "Ask a statement's plan" below, or
another one that has `.recover`. The one that a shell finds first can lack it, as that of the Android SDK does. So look
before you begin: `sqlite3 :memory: .recover` prints a line `BEGIN;` among others, and one that lacks it says
`unknown command`.

**The log can be another database's.** So where the file and the log both have bytes, and no program was shown to have the
two open together, take "See whose a log is" above before these steps, and then these steps by what it says:

- *The log is the file's own*, or it has no bytes: with copies of the two.
- *Another one that it found is*: with copies of the file and that log.
- *None is*: with copies of the file alone, or, where it had you add the rows of the log, with copies of the file that you
  came back with, which has them. They are not added once more.
- *The file is empty or lost*, so that there is nothing to compare: with the log alone, by the first point of step 2. Show
  the owner the rows before you use one, beside those of a backup: they say whether these are of this database.

Where no log of the file's own is there, or one of no bytes, the last writes can have been in it: tell the owner that each
row after the last one that you have can be missing.

1. **Open a copy as it is.** Where the file is empty or lost, go on to step 2. Look with `sqlite3 copy/app.db` at the rows of
   each table and at `PRAGMA integrity_check`. The log can have the pages that are damaged in the file.
   - Where the check says `ok`, show the owner of the data how many rows there are, which is the last, which of them have
     zeros in the place of a part of a long value, and how they differ from a backup, by the two statements under step 2 of
     "Write copied rows into a backup" below. The `ok` proves nothing alone.
   - Where the owner says that the rows are right, end `sqlite3`, and look that no log with bytes is beside the file. That
     file is what you end with. It goes to `F` without a log, as is said above these steps.
   - Where it answers with an error or anything else, or the owner misses a row, go on to step 2.
2. **Take the rows out by `.recover`**, in another new copy, as the open of step 1 can have deleted the log in the first.
   - **Where the file is empty or lost, make one out of the log first**, in a new folder `copy` that has neither of the two.
     Beside an empty file, or none, `sqlite3` takes the path for a new database, and deletes the log, `.recover` too:
     `rows.sql` has no row then, and no error says so. The last line but one has the path of the log that you keep:

     ```sh
     sqlite3 copy/app.db "PRAGMA page_size = 4096; PRAGMA user_version = 0"
     dd if=/dev/zero of=copy/app.db bs=1 count=1 seek=1073741823 conv=notrunc
     dd if=/dev/zero of=copy/app.db bs=1 count=4 seek=92 conv=notrunc
     cp kept/app.db-wal copy/app.db-wal
     sqlite3 copy/app.db "PRAGMA wal_checkpoint"
     ```

     - The page size is that of the log: `od -An -tu1 -j8 -N4 kept/app.db-wal` prints it as four numbers. It is the third
       times 256, as 4096 is of `0 0 16 0`, or 65536 of `0 1 0 0`.
     - The second line makes the file a GiB long, of which the disk holds next to nothing. Where the last one says
       "malformed", the database was larger: begin again with a larger number after `seek=`. It is right where it prints
       three numbers, of which the first is 0 and the other two are the same. The file then has the length of the lost one,
       with the pages of the log in it, and zeros for every other.
     - For a database in UTF-16 one more line goes after the third, that of the point on the encoding below. Without it the
       texts of a log that has no first page are lost, and nothing says so.
     - Make no table in that file, as its page can be one that the log has, whose rows would then be read as those of that
       table.

     Where the log had no first page, as one that was begun after the last had been copied into the file, the rows are all
     in `lost_and_found`, of which a point below speaks. They are those on the pages that were written since, old rows among
     them. Every other row of the lost file is in no place but a backup.

   Then give these commands. The first reads the log beside the file too, and does not say so:

   ```sh
   sqlite3 copy/app.db .recover > rows.sql
   sqlite3 -cmd "PRAGMA foreign_keys = OFF" rows.db < rows.sql
   sed 's/^INSERT OR IGNORE INTO/INSERT INTO/' rows.sql | sqlite3 -cmd "PRAGMA foreign_keys = OFF" check.db
   ```

   **Where `rows.sql` is empty after the first, `sqlite3` read nothing, as it has no `.recover`.** The other two say no word
   of it, and leave an empty `rows.db`, which says nothing of the file: delete that, and begin this step again, with a new
   copy and a `sqlite3` that has it, as that of this package.

   The second makes `rows.db`, with the tables and the rows that could be read. Leave the `-cmd` out of neither: without it a
   row that refers to another one is lost where the other is not there yet, or is lost itself. The third is for what it
   prints alone, as the second leaves out a row without a word where its key is taken or it breaks another rule of its table.
   A damaged page can give one key twice. `check.db` is not used after that.

   - **Where the first command says "file is not a database", or `head -c 15` of the file prints something else than
     `SQLite format 3`, the first 100 bytes of the file are lost.** They hold no row, but the size of its pages and the encoding
     of its texts. Make a new copy again, with new names for all that the commands write, and give its file those of a new
     database before the first command:

     ```sh
     sqlite3 header.db "PRAGMA page_size = 4096; PRAGMA encoding = 'UTF-8'; CREATE TABLE t (x)"
     dd if=header.db of=copy/app.db bs=100 count=1 conv=notrunc
     dd if=/dev/zero of=copy/app.db bs=1 count=4 seek=92 conv=notrunc
     ```

     - 4096 is the usual size of a page. The log has that of its database, as is said under the lines above that make a file out
       of one, and `PRAGMA page_size` in the backup says it too. `PRAGMA encoding` in the backup says the encoding, or whoever
       wrote the program knows it: `UTF-8`, `UTF-16le` or `UTF-16be`.
     - By a wrong size or a wrong encoding no command says an error: `rows.db` has no table and no row, though the file has pages,
       or the texts in `lost_and_found` are empty, cut after a letter, or of wrong letters. Where nobody knows the two, take the
       lines with each size from 512 to 65536, each twice the one before, and with each encoding, in a new copy and with new
       names. The right ones are those with which the tables come, or the texts can be read.
     - Where the file has fewer bytes than one page, as where a text of a few bytes was copied over it, nothing of the database is
       left in it: count it as lost, and begin with the first point of this step, with the log. Without a log it gives no row.
   - **Write the encoding of a database in UTF-16 into the file that you make out of a log**, as SQLite reads zeros there as
     UTF-8, and the texts are lost or wrong as is said in the point before. Where the log has the first page the line is not
     needed, and does no harm. For `UTF-16le` give it after the third line of those that make the file, and then the commands
     that follow:

     ```sh
     printf '\002' | dd of=copy/app.db bs=1 seek=59 conv=notrunc
     ```

     - For `UTF-16be` it has `'\003'` in place of `'\002'`. For `UTF-8` nothing is to be written.
     - A `PRAGMA encoding` in the first line of those that make a file out of a log does not do it: SQLite writes the encoding
       into a file with its first table.
     - Where nobody knows the encoding, take the commands without the line, with `'\002'` and with `'\003'`, each in a new
       copy and with new names, as is said in the point before.
   - The second and the third command each print `defensive off`, or nothing at all, as with `sqlite3` 3.46.1: that goes by
     the version, and neither is an error. **Any other line of theirs says that a statement of `rows.sql` did not do its
     work**, which writes a row, or makes a table, an index or a trigger. The line names its first line, as
     `near line 689`, and `sed -n '689p' rows.sql` prints that one.
     - Of a row, show it to the owner of the data beside the one that `rows.db` has under that key: each can be the right
       one, or both, or an old one that the damage brought back. Where the two are the same, one is enough, but a page that
       is there twice stands in the place of another, whose rows are lost: step 3 has you look for them. Otherwise change a
       copy of `rows.sql` as they say: empty the line of the row that does not hold, which leaves the others their numbers,
       or give one of the two a free key. Where a value does not fit its column, the row is a damaged one, and they say what
       it is to be, or that it is left out.
     - Of a table, an index or a trigger, write the definition that the backup has, or whoever wrote the program, in its
       place in a copy of `rows.sql`.
     - Give the changed copy to the second and the third command, with new names for `rows.db` and `check.db`, until each
       line that is left is one of which you told the owner. Keep `rows.sql`: a row that is not in `rows.db` is there still.
   - `PRAGMA user_version` and `PRAGMA application_id` are 0 in `rows.db` where the first 100 bytes of the file were lost and
     the log has no first page, and a program that goes by the first would change the tables again. Give `rows.db` the numbers
     that the backup has, or that the owner of the data or whoever wrote the program knows, by
     `PRAGMA user_version = <number>` and `PRAGMA application_id = <number>`. Where nobody knows one of them, tell the owner
     that it is 0.
   - A table `lost_and_found` in `rows.db` has rows of which nothing tells the table. Show them to the owner, those of one
     table together, and write into the table those of which they say so, after `PRAGMA foreign_keys = OFF`, without which a
     row that refers to a lost one is refused. Look that all are there, and then drop `lost_and_found`: `rows.sql` has each
     of its rows still.
     - **Where the first page was lost, the definitions of the tables were, and every row can be in there**, with no table
       beside it and no line that says so. Make the tables by the definitions that the backup has, or whoever wrote the
       program. `grep -a 'CREATE ' copy/app.db` prints those that the page shows still, each to its end or in part.
     - The rows with one number in `rootpgno` are those of one table or of one index, and nothing says of which: tell it by
       the number of the columns and by their values, and have the owner say it where two tables are alike. Where the pages
       above them are lost, the rows of one table can have several numbers.
     - Where `id` is a number, it is the rowid of a row of a table. That is the key of a table that has an INTEGER PRIMARY
       KEY, and the column of that key is NULL among the others: take it from `id`, as SQLite would make up another.
     - **Where `id` is NULL, it is a row of a table WITHOUT ROWID, or an entry of an index.** An entry repeats columns of a
       row of a table, and has the rowid of that row last, or the key of a table WITHOUT ROWID. Write no entry into a table.
       Where the row that it repeats is nowhere, the entry is what is left of it, and the point on indexes after these says
       what becomes of it. SQLite makes an index also for each UNIQUE, and for a PRIMARY KEY that is no INTEGER one.
     - `c0`, `c1` and so on are the columns in the order in which the row has them, which is that of the definition, but
       WITHOUT ROWID the columns of the key come first. `nfield` says how many the row has. A generated column that is
       VIRTUAL, as one is that is not called STORED, is not among them, and each column after it stands one place earlier
       than in the definition. Write no generated column: SQLite works it out. One that was added to the table after the row
       was written is not among them either: it has its default value.
   - **An index can have rows still that its table has lost**, as the two are on pages of their own, and `.recover` says no
     word of them where it could read the definitions. Look for them wherever a table has an index, a UNIQUE or a PRIMARY KEY
     that is no INTEGER one, also where no row seems to be missing: rows that are lost at the end leave no gap in the keys.
     Take these commands twice, each time in a new folder with new names for what they write: once with a copy of the file
     alone, and once with a copy of the file and its own log, but never with another log. **Before you give them, put the size
     of the page less 100 in the place of 3996**, as the second point under them says: by a number that is too large pages
     with rows are gone. The entries of the last writes are in the log alone, and one that is whole in the file can be on a
     page that is damaged in the log, so neither gives all. Where no log of its own is there, once is enough.

     ```sh
     sqlite3 copy/app.db "PRAGMA wal_checkpoint"
     dd if=/dev/zero of=copy/app.db bs=1 seek=100 count=3996 conv=notrunc
     sqlite3 copy/app.db .recover > pages.sql
     sqlite3 -cmd "PRAGMA foreign_keys = OFF" pages.db < pages.sql
     sqlite3 pages.db "SELECT * FROM lost_and_found WHERE id IS NULL"
     ```

     - The first writes the log into the copy, and prints three numbers. Where it says "malformed" the first page is damaged:
       go on all the same, as the log is written into the copy too. Look that no log is beside it then.
     - The second writes zeros over the first page behind its first 100 bytes, so that no definition is read and every page
       comes out as rows of `lost_and_found`. The `count` is the size of a page less 100, and 3996 is for the usual 4096.
       `od -An -tu1 -j16 -N2 app.db`, given to the file from which you made the copy, prints the size as two numbers, of which
       it is the first times 256, as 4096 is of `16 0`, 1024 of `4 0`, or 65536 of `0 1`.
     - Where the first 100 bytes of the file are lost, give the three lines above that begin with `sqlite3 header.db` before
       these, in both copies, with the page's size and the encoding that you found there. Otherwise the file has both, and
       nothing is to be written for the encoding.
     - Where you made the file out of a log, take the commands once, with a copy of the file so made: the log is in it.
     - The last command prints the entries. The columns of an entry are those of its index, in the order of its definition, and
       after them the rowid of the row in the table, or the key of a table WITHOUT ROWID. Compare that with the keys in
       `rows.db`: one that is not there is of a row that is lost, or of one that was deleted, and the owner says which. One that
       only the file alone gives can be of a row that the last writes deleted or changed: say so to the owner. For the
       index of one column, whose number in `rootpgno` is 3 here, and a table `"t"` with the key `"id"`, this gives those alone,
       after `ATTACH 'rows.db' AS "read";` in `sqlite3 pages.db`:
       `SELECT * FROM lost_and_found WHERE id IS NULL AND rootpgno = 3 AND c1 NOT IN (SELECT "id" FROM "read"."t");`
     - Where the entries of one row, those of several indexes together, have every column of the table, write the row into
       `rows.db` by them. Otherwise tell the owner what they have of it, and write it only with what the owner gives for the
       rest.
   - A copy that a program wrote as it lost a file or met a damaged one is not the backup meant here. It can have rows that
     neither a backup nor the damaged file has: before what you end with is put at the path, compare the two as *Anything
     else* in step 2 of "Watch the files of an open database" above says, from "Before you open the database again" on.
   - Where there is a backup, `rows.db` is the database of the rows alone of "Write copied rows into a backup" below: take
     the steps 2 and 3 there. Where there is none, take step 3 there with a copy of `rows.db`. What you have then is what you
     end with: come back with it to step 3 here.
3. **Tell the owner of the data what is missing.** See first that what is known of the damage explains all of it: a line that
   was written over the beginning of the file damages no page further on. What it does not explain can come from the disk or
   the memory of the machine: have them looked at before the new file is put there, and tell the owner. A page that is
   damaged, or that a shorter text cut off the file, is in no place where the log does not have it, and only an index can have
   something of its rows, as the point on indexes in step 2 says. A row that the backup has and `rows.db` has not was in such
   a page, or was deleted since the backup: name these too. Look for gaps in the keys of each table, also between two rows: a
   gap is a page that is lost, or rows that were deleted, and the owner says which. The last keys show no gap: say which they
   are. Name each row that is in `rows.sql` alone, by the lines of step 2, too. `PRAGMA foreign_key_check` in what you end
   with names the rows that refer to one that is lost: delete none of them, and name them as well. Name each value too that
   has zeros in place of a page, by the statement with `zeroblob(500)` of "Write copied rows into a backup" below, given to
   what you end with. Then look for texts that `.recover` cut or changed, as the points below say, tell the owner all of it at
   once, and go on as is said above these steps.
   - `.recover` says no word of it. It ends a text at its first NUL, the character 0. In a database of UTF-16 it makes one
     other character of a half of a surrogate pair without its other half and of what follows it, a NUL too. An older
     `sqlite3`, as 3.46.1, changes a U+FFFE and a U+FFFF there too, and takes away a U+FEFF that a text begins with.
   - Where an open gives the tables, that of step 1, or that of a new copy of a file whose first 100 bytes you put back, or
     that you made out of a log with the first page, a comparison names each such text. Start `sqlite3 copy/app.db` in the
     folder that has `rows.db`, and give it this for each table `"t"` and each column `"x"` that can hold a text. `"id"` is
     the key of the table: `"rowid"` where it has none, and each column of it, joined by `AND`, where it has several:

     ```sql
     ATTACH 'rows.db' AS "read";
     SELECT "t"."id", hex("t"."x"), hex("r"."x") FROM "main"."t" AS "t" LEFT JOIN "read"."t" AS "r" ON "r"."id" = "t"."id"
       WHERE typeof("t"."x") = 'text' AND CAST("t"."x" AS BLOB) IS NOT CAST("r"."x" AS BLOB);
     ```

     Each row has the key, the whole text as the damaged file has it, and what `.recover` made of it, both in `hex`, as the two
     can look the same otherwise. The last is empty where `rows.db` has no row with that key: the key itself was cut then.
   - Where a page is damaged, it ends with an error, which can be printed above the rows, and what it gave is not all. Ask for
     a range of keys at a time then, by `AND "t"."id" BETWEEN 1 AND 50` before its `;`. The gaps in the keys of `rows.db` show
     where the damaged pages are: leave the keys of a gap out, and halve a range beside one that gives an error. Ask for a key
     alone by `AND "t"."id" = 90`, and never by `BETWEEN`, which reads on to the next key and can fail for one that is whole.
     You are at the end once each key that `rows.db` has was in a range without an error, or was asked for alone. Where one
     gives an error alone too, nobody has compared its text: tell the owner which key that is.
   - Show the owner each text that it names, both ways, and ask which they want as it was. In the `hex` an `a` is `61` in
     UTF-8, `6100` in UTF-16le and `0061` in UTF-16be, and a NUL is `00` or `0000`. Of one that has hundreds of `00` on
     end a page is missing: the owner says what becomes of it.
   - Write back those that they want, in the database that you end with, never in the damaged one:
     `UPDATE "t" SET "x" = CAST(x'0A6C007A' AS TEXT) WHERE "id" = 17;`, with the first `hex` of its row in place of `0A6C007A`,
     which is in the encoding of the database, and in place of `17` its key as that database has it. Then give the comparison
     again in the same ranges, with the database that you end with in place of `rows.db`. A damaged page gives its error again.
     The rows are the texts that the owner did not want back and those that the owner or a backup has otherwise, and no other.
   - Where no open gives the tables, nothing names these texts: tell the owner that a text can be cut or changed so.

## Write copied rows into a backup

Do this in a new folder, never at `F`. While you keep the backup, the log and the statements, you can begin again after a
mistake.

This is for one database, and what was read of it. Two databases that each have rows are joined by "Join two databases that
each have rows" below.

1. **Make a new database of the rows alone**, with `sqlite3`: the `PRAGMA encoding` first, then the tables by the
   definitions that were copied out, but for `sqlite_sequence` and the inner tables of a full-text index, which SQLite makes
   itself, and the `PRAGMA user_version`. Run the statements after `PRAGMA foreign_keys = OFF`, and make the triggers last,
   as they act on each row written. Where a program gave the rows of a file that was deleted or renamed, they are whole, and
   a backup would bring back deleted ones: go on to step 3 with this database. They are not known to be whole where another
   file was at the path since, where the log or the `-shm` file was lost before the file, or where a program opened the file
   under its new name: take step 2 then.
2. **Look first whether two programs with different files or different `-shm` files wrote, or one wrote to the file while
   the log that was read was not beside it. Where one of these is so, or nobody knows, add nothing by the points of this
   step.** Nothing in the files says it: ask the owner, and whoever runs the programs, which of them wrote to the database
   since the log was begun, or, where no log was read, since the backup was made, and under which path. It is so of a file
   that was found under another name than its log and has a row or a value that was written after it had that name. Both can
   have given one key to a row of their own, and one of the two would be lost, and a row that the log deleted would come
   back without a word. Take the steps 2 to 5 of "Join two databases that each have rows" below in place of this step, with
   the backup as A, the database of step 1 as B, and as the backup from before they parted one from before the second file
   or `-shm` file was there, or before the log was taken away, where there is one. **Where both can have given one key to a
   row of their own, ask the owner first whose rows keep their keys**, as somebody can hold their numbers. The database that
   has those rows is A, and the other is B, whichever of the two is called the backup here. Where nobody knows whether one
   of these is so, nobody knows when they parted: count no backup and no file as one from before, and ask the owner of each
   key that both have, as is said there. In place of step 1 there, do this: copy the backup to a new folder, with the log
   and the journal that were kept with it, but for one log: that out of which the rows of the database of step 1 here were
   read, as by `.recover`, stays out. Where a running program gave these rows, they were read out of no log, and the copy of
   `F` and `L` that you made as two programs had different `-shm` files is taken with its log. Where the backup is a copy
   into which a step has had you write its own log, it is right as it is. Open the copy, give it `PRAGMA journal_mode =
   DELETE`, which answers `delete`, and end `sqlite3`. The database of step 1 here is one file already, and is taken as it
   is. What the next paragraph says of zeros holds for its rows there too. Then go on to step 3. The backup is here also the
   file that the step which sent you names as one, whether or not the owner has another. Only where there is neither, the
   last paragraph of this step holds in place of all this.

   **In every other case, of a file or a log that was emptied, cut, written over or damaged, or of a log that does not fit its
   file, add to a copy of the backup the rows that it lacks, and change no other row there.** SQLite can read a missing page
   as zeros, or what was written over it. In a row of more than 4061 bytes, or 1002 in a table WITHOUT ROWID (with the usual
   pages of 4096), a part of a long text or blob, and the columns after it, can then be wrong without an error, and
   `PRAGMA integrity_check` says `ok`. So what was read never takes the place of a row of the backup by itself. This names the
   rows of a table `"t"` with the key `"id"` that have such zeros in the column `"x"`, where a blob can have them by right,
   and nothing names those with other wrong bytes. The 500 is for pages of 4096 and more. For smaller ones write
   `(page - 12) * 32 / 255` in its place, without what comes after the point: 255 for 2048, 126 for 1024 and 62 for 512. Where
   a lost page had the values of several columns the zeros are shared among them, and neither this nor the `grep` need name
   the row: look then also for each text with a zero byte in it, by `instr(CAST("x" AS BLOB), zeroblob(1))`, or by
   `zeroblob(3)` where the `PRAGMA encoding` is a UTF-16, as every plain text has single ones there. A lost number is read as
   0, which nothing tells from a real 0: show the owner each row that has a 0 in any column and is longer than one page holds
   of it:

   ```sql
   SELECT "id" FROM "t" WHERE instr(CAST("x" AS BLOB), zeroblob(500));
   ```

   - Copy the backup with the log and the journal that were kept with it, open the copy, and `ATTACH` the database of step 1
     as `"read"`. Then write each row whose key the copy lacks.
   - `SELECT * FROM "read"."t" EXCEPT SELECT * FROM "main"."t"` then gives the rows that the backup has with other values.
     Give the owner each beside the backup's, to say which holds, but for those of which they have said it in an earlier
     step, also of another section, with these same two before them. Until then the backup's stays. Write the values that
     they choose, and delete a row of which they say that it was deleted. A change that a column's COLLATE does not see, as
     of case under NOCASE, is not among them.
   - Name to the owner also the new rows of more bytes than that, first those with such zeros, the keys that failed, and
     those that gave no row. Delete none by yourself.

   These facts decide how the rows are written:
   - Match a row by the table's own key, never by a rowid that is not its INTEGER PRIMARY KEY: a dump numbers the rowids
     anew, and so does a `VACUUM`, that of `vacuum()` too, where the table has no index.
   - Into a table without any key write none by yourself. Give the owner what the `EXCEPT` gives, by the statements with a
     `count(*)` of step 2 of "See whose a log is" above, and write those of which they say that they are missing. It says
     nothing of a row that both have as many times, and one can be missing there too: what was read lacks rows which nobody
     deleted, and of two equal ones, an old one and a new one, it can have the new one alone. Give the owner these as one
     list, and tell them so.
   - A new row that has the value of another row in a UNIQUE column is refused: give the owner both.
   - Drop the backup's triggers before, and make them again after, in the same transaction. Rebuild a full-text index that
     they keep.
   - Give `PRAGMA foreign_keys = OFF` before the `BEGIN`. A row that `PRAGMA foreign_key_check` names after refers to one
     that was not saved: delete nothing for it, and tell the owner.
   - Where the backup's tables have other definitions than those that were copied out, make that change first.

   Where you have no backup, and the step that sent you here named no file as one, the database of step 1 is the result.
   Name to the owner the same rows and keys of it as in the third point above, those with zeros first, and in step 3 leave
   out what is compared with a backup.
3. **Look at the result**: `PRAGMA integrity_check` says `ok`, and with a second copy of the backup attached as `"old"`,
   `SELECT * FROM "old"."t" EXCEPT SELECT * FROM "main"."t"` gives no row after step 2, but those that the owner had changed
   or deleted there, and those that have a new key now. Compare the result with the other backups of the owner in the same
   way, and tell them of each row that it lacks. Then give `PRAGMA journal_mode = DELETE`, which answers `delete` when all
   is in the one file, end `sqlite3`, and go back to the step that sent you, with that file.

## Join two databases that each have rows

This is for rows of two databases that the owner of the data wants in one, such as those of two programs that had different
files. The one whose rows keep their keys is called A here, as the owner says which it is, or that of the more rows where
the owner does not mind, and the other B. Where a step of another section sent you to step 2 here, it says which two files
are A and B, and what is done with them in place of step 1, and the steps below mean those by the A and the B of step 1. Do
it in a new folder, never at `F`, with `sqlite3`. While you keep both files and their logs, you can begin again after a
mistake.

1. **Write each of the two into one file.** Copy each file with its own log to a new folder, the log under the name of that
   copy and `-wal` after it. Where no program was shown to have the two open together, and no step of any section has said
   that the log is the file's own, take "See whose a log is" above first, and come back here. SQLite finds a log by this
   name alone, and opens the file without the rows of the log, and without a word, where one of the two was renamed. Open
   each copy, give it `PRAGMA journal_mode = DELETE`, which writes the log into the file and answers `delete`, and end
   `sqlite3`.
2. **Ask the owner whether the two come from one database**, as a backup that was put back and the file from which it was
   made do, or two copies of one file. Look yourself too: where many rows are the same in both, they do. What the owner has
   said in an earlier step, also of another section, holds here and in the next steps: ask of a row only what they have not
   said of it.
   - *They do not.* What a backup of one of them has says nothing of the other then. Go on to step 3, whose last point has
     the owner asked about the rows that are the same in both, as each new database can begin with some.
   - *They do.* A row that both had before they parted is one row, also where the two differ in it now: one side changed it,
     or both did. It is there once, under its key, with the values that the owner says hold. Where one side lacks such a
     row, it was deleted there, and the owner says whether it stays deleted. But a side that was read out of a log alone, or
     out of a damaged file, lacks also rows that nobody deleted, as it has only the pages that could be read. Say so to the
     owner, and ask which of these rows were deleted: every other one stays. All this is of tables that have a key. The rows of
     one without any are told apart by their number, in step 4 alone.
     - Which rows these are, a backup from before they parted shows: those whose key is in it. Where the two are one file
       with two logs, that is the file alone, as it was found, before its own log was written into it, unless it has rows
       that a program wrote since: look for a row or a value of which the owner says so. Where nobody knows whether it has,
       it is no such backup. Without such a backup ask the owner of each key that both have: is it one row, or two? Show
       them the rows that are the same in both to the letter as one list, and each of the others beside that of the other
       side.
     - A row whose key is not in that backup, and that one side alone has, is that side's own, as one that stood in a log
       which the other side never had. Nobody deleted it: step 4 writes it, and the owner is not asked. But where that
       backup is an older one, and a program wrote after it and before the two parted, take the next point for it: both can
       have had the row, and the other side can have deleted it. The file alone, of one file with two logs, is no such older
       one.
     - **Where there is no such backup, a row that one side alone has can be that side's own, or one that the other side
       deleted, and nothing in the two tells which. Ask the owner of each: is it to stay?** Show them these as one list,
       before step 3, each with the side that has it. One that is not to stay is a deleted one in step 4: it is not in the
       result. Where one side was written without a log that was lost or left behind, tell them what each can be:
       - One that only this side has was written there since, or was deleted by the writes in the log, and comes back where
         nobody says so. Or it is an old one that nobody touched, where the other side was read out of a log alone, which has
         only the pages that were written since the last copy into the file.
       - One that only the other side has is a last write that stood in the log, or an old row on a page of the log, which was
         deleted since on this side, and comes back where nobody says so.
     - After they parted, both can have given one key to a row of their own. Those are two rows.
3. **List the keys that both gave to rows of their own, before you write a row.** Open a copy of the A that step 1 made, and
   `ATTACH` the B of step 1 as `"read"`. For a table `"t"` with the key `"id"` this gives each row of B whose key has
   another row in A:

   ```sql
   SELECT * FROM "read"."t" WHERE "id" IN (SELECT "id" FROM "main"."t") EXCEPT SELECT * FROM "main"."t";
   ```

   - For a key of two columns it is `WHERE ("a", "b") IN (SELECT "a", "b" FROM "main"."t")`. For a full-text index that
     keeps its texts itself the key is the `rowid`, which `*` does not give: write `SELECT "rowid", *` in both places. Leave
     its inner tables alone, here and in the next steps: SQLite writes them. A table without any key has no row on the list:
     step 4 says which of its rows are written.
   - Leave out those that are one row by step 2. Of every other one both rows hold. Put it on the list, with its table, its
     old key and a new one that neither database has: above the last key of both, and above every key that a program
     confirmed, by its messages and lists, also one that has ended, or that the owner knows of, as somebody can still hold
     the number of a row that was deleted, or that is lost. Where the key is no number that the programs counted, such as a
     name, the owner says what the new one is.
   - **Put on the list too each row of B whose key a program confirmed for another row, though A lacks that row**, unless the
     owner says that the row of B keeps the number.
   - **Then put on the list each row of B that refers to a row on the list, and whose key A has too**, but for one that is
     one row by step 2, and go on until none is added. Such a row can be the same in both to the letter, and still be
     another one: the row of A refers to that of A. What refers to what is in the `REFERENCES` of the definitions, and in
     columns of which only whoever wrote the program knows. Where you can ask nobody who does, go by the definitions, and
     tell the owner so.
   - In a table with a key, what is the same in both and not on the list is written once. `INTERSECT` in the place of
     `EXCEPT`, without the `WHERE`, shows these rows. Leave out those that are one row by step 2, and ask the owner of the
     others: both programs can have written the same, and mean two rows. A row that only one of the programs confirmed is
     one row. Put on the list those that they say are two, and then again what refers to them.
4. **Write the rows of B into that copy of A, in one transaction.** Write each row whose key A lacks under its own key,
   unless the owner wants it to stay deleted, and each row on the list under its new key. In every row that you write, give
   each column that refers to a row on the list the new key of that row. Without this it refers to the row of A that has the
   old key, `PRAGMA foreign_key_check` says nothing, and the row looks the same as in B. Then write the values that the
   owner chose in step 2, with the new key where one refers to a row on the list, and delete from the copy each row that B
   had deleted and that the owner wants to stay deleted. The facts under step 2 of "Write copied rows into a backup" above
   hold here too, but for that of a table without any key.

   Of a table without any key, go by the number of times that each row is there, as equal rows are as many rows, of which
   `EXCEPT` and `INTERSECT` show one:
   - *The two do not come from one database*: write each row of B, as many times as B has it.
   - *They come from one, step 2 has a backup from before they parted, and neither of the two was read out of a log alone or
     out of a damaged file*: write each row as many times as B has it, less the times that this backup has it. Where B has
     it fewer times than the backup, ask the owner whether it was deleted, and take it out of the copy as often as they say.
   - *They come from one, and there is no such backup, or one of the two was read out of a log alone or out of a damaged
     file*: **write none of them by yourself.** A can have each already. Show the owner each row with the number of times
     that A has it and that B has it, those of which the two numbers are the same as one list, and write as many as they say
     are missing, or take out as many as they say were deleted. Tell them of a side that was read so that it lacks rows
     which nobody deleted. So a smaller number there says nothing of a deletion, and of two equal rows, an old one and a new
     one, it can have the new one alone: one can be missing also where the two numbers are the same.
5. **Look at the result.**
   - `PRAGMA integrity_check` says `ok`, and `PRAGMA foreign_key_check` names no row that it does not name in A or in B.
   - The rows of which the owner decided in step 2 are as they said: with the values that hold, or not there. The next three
     points find these too, and each row that refers to one of them: do not change them back. Of every other row the points
     hold as they stand.
   - Each row of A is there as it was: the `EXCEPT` of step 3 of "Write copied rows into a backup" gives none, with a second
     copy of the A of step 1 as `"old"`.
   - Each row of B is there once, under its own key or under the new one of the list. Count them, and compare the other
     columns. In a table without any key, count how many times each row is there: as many as in A and in B together, less
     those that are one row, or as many as the owner said in step 4.
   - Each row of B still refers to what it referred to: for each reference, read the row together with the one to which it
     refers, by a `JOIN`, in B and in the result, and compare the columns that are no keys. Where B lacks the table or the
     row to which one refers, there is nothing to join in B: compare the columns that refer then, which are to have the
     same key in the result as in B. The row of A that has this key is the one that B means where it was there before they
     parted: the backup from then shows it, and without one ask the owner of the rows of A to which rows of B refer so,
     shown as one list. Where it was not there then, the row that B means is lost, and the one of A is another. Ask the owner
     to which row it is to refer. Where they do not know, give the column a key that no row has, and tell them the row and the
     key that it had: `PRAGMA foreign_key_check` names it then, as it does in B.
   - Compare the result with the owner's backups too, and tell them of each row that it lacks.

   Give the owner the list of the old keys and the new ones. Then give `PRAGMA journal_mode = DELETE`, end `sqlite3`, and go
   back to the step that sent you, with that file.

## Ask a statement's plan

Which index a statement uses depends on the SQLite that runs it, its release and the options it was built with: the
system's `sqlite3` may show another plan than the program gets, and a plan seen under another library is to be looked at
again here. The package carries SQLite's own command-line program, built from the same files with the same options, and one
more, by which it has the `.recover` of "Read the rows out of a damaged file" above (some systems' `sqlite3` has none):

```sh
swift run -c release --package-path .build/checkouts/one-sqlite sqlite3 -readonly app.db "EXPLAIN QUERY PLAN SELECT …"
```

It opens the database, so look first that the file is there and not empty, as at the end of "Use" above: beside an empty one
`sqlite3 -readonly` deletes the log.

The path is the one SwiftPM checks the package out to, so the program is of the release the caller is pinned to. It is
built when first asked for, and is no part of a program that uses the package. Run it as the user the program runs as:
beside a file nobody has open it leaves a `-shm` and an empty `-wal`, which the next open must be allowed to write.

A test holds the plan of one statement through `rows`, by `EXPLAIN QUERY PLAN \(sql: statement)`. Of a list of statements so
held, a new one is missing until somebody adds it. OneSQLiteTesting's `statementsThatRan(on:_:)` gives each statement that
ran on a database while its closure did, with the lines of its plan, so a test refuses each line of a table read whole that it
does not excuse, in a statement that nobody told it of too:

```swift
import OneSQLite
import OneSQLiteTesting
import Testing

/// The lines of a plan that can be of a table read whole. Excused are a table that stays small, and a list of the call's own.
/// By the bytes: to Swift a blank and an accent that a name begins with are one Character.
func wholeReads(
  in plan: [String],
  excusing excused: [String] = [
    "SCAN settings", "SCAN json_each VIRTUAL TABLE INDEX 1:",
    "SEARCH json_each VIRTUAL TABLE INDEX 1:",
  ]
) -> [String] {
  plan.filter { line in
    let bytes = line.utf8
    let isMinOrMax = bytes.starts(with: "SEARCH ".utf8) && !bytes.contains(" USING ".utf8)
    let canBeWhole =
      bytes.starts(with: "SCAN ".utf8) || bytes.contains(" AUTOMATIC ".utf8) || isMinOrMax
    return canBeWhole && !excused.contains { $0.utf8.elementsEqual(bytes) }
  }
}

let statements = try await statementsThatRan(on: db) { try await deleteOldNotes(in: db) }
for statement in statements {
  let found = wholeReads(in: try statement.plan)
  #expect(found.isEmpty, "`\(statement.sql)` can read all of a table: give it an index, or excuse the line")
}
```

- A line that begins with `SCAN` is not always a whole table. `SCAN … VIRTUAL TABLE …` is what SQLite writes of `json_each`, and
  so of each list, of a `pragma_…` table and of a full-text index, of one that is searched by `MATCH` too; `SCAN CONSTANT ROW`
  and `SCAN 2-ROW VALUES CLAUSE` read no table; a CTE or a subquery that is scanned has its own name in the line. But
  `SCAN notes USING INDEX …` reads all of the index. A table that the statement gives an alias has that in its line, and not
  its name.
- A table can be read whole with no such line, and the sample refuses two that tell of it. `SEARCH … USING AUTOMATIC …` makes
  an index of the whole table for the one statement. `SEARCH notes` with nothing after it is a `min()` or a `max()`, which reads
  all rows where no index has them in order. The `max()` of an `INTEGER PRIMARY KEY` has that line too and reads one row: excuse
  it, and know that the line then passes for every other `min()` and `max()` of that table. `SEARCH json_each VIRTUAL TABLE …` is
  one over a list.
- A table can be read whole with no line at all, which no test of the lines tells. A DELETE of all rows has none where its
  table has no trigger and no foreign key, neither one of its own nor one that refers to it, and there an `INSERT INTO …
  SELECT *` from a table of the same columns can have none too. The statements of a trigger have none in the plan of the one
  that fires it.
- A foreign key has a line of its own in a statement that can leave a row without the one it refers to: the look for such rows,
  `SCAN children` where that table has no index for the key, and `SEARCH children USING …` where it has one. So the sample
  refuses a foreign key without an index in each of these that ran in the closure, and it needs no test of its own there:
  - a DELETE from the table referred to, and a REPLACE into it, which has the line also where it replaces nothing;
  - an UPDATE of it that sets a column referred to, and an upsert whose DO UPDATE does. One that sets other columns has no such
    line;
  - an INSERT of several rows into it, and one of a single row where the key is `DEFERRABLE INITIALLY DEFERRED`.

  An INSERT into the table that refers has none, as it finds the row referred to by that one's own key. Of `ON DELETE CASCADE`,
  `SET NULL` and each other action the plan shows the same look and no more: the statement by which SQLite then deletes or
  changes the rows found has no line, and neither has the look for rows that refer to those. So a key without an index that is
  met only through another key's action is refused once a statement on the table that it refers to itself runs in the closure;
  the steps below show it without that.
- SQLite chooses a plan by the schema and the statistics (`ANALYZE`) of that very database: where the program's own has other
  statistics than the test's, or an older schema, it may choose another there. A second `ANALYZE` reaches the connections of an
  open database only once it is opened again.
- The documentation of `statementsThatRan(on:_:)` says what counts as run, what is left out, and how many statements it
  keeps.

The plan tells whether one statement has its index. It does not tell of a `SEARCH` that visits more rows as the database grows, as
one by an index of a column that most rows have the same value in, of a statement that the program runs once for each row, or of
what a trigger, a foreign key's action or a full-text index does. For these the same call gives each statement's `steps`: the
instructions that SQLite ran for it, which follow the rows visited and are the same on each machine and under any load, and its
`runs`. A test does the same work on a small and on a larger database, with as much to change or to give in both, and refuses each
statement that took more steps on the larger one:

```swift
import Foundation
import OneSQLite
import OneSQLiteTesting
import Testing

/// A line for each statement that took more than half as many steps again on the larger database.
func grown(from small: [StatementThatRan], to large: [StatementThatRan]) -> [String] {
  // by its bytes, as SQLite reads it: two Strings are equal also where only the way an accent is written differs
  let before = Dictionary(
    small.map { (Array($0.sql.utf8), $0) }, uniquingKeysWith: { first, _ in first })
  return large.compactMap { statement in
    let (runs, steps) = before[Array(statement.sql.utf8)].map { ($0.runs, $0.steps) } ?? (0, 0)
    guard statement.steps > steps * 3 / 2 else { return nil }
    return
      "`\(statement.sql)` ran \(runs) times in \(steps) steps on the small database, and \(statement.runs) times in \(statement.steps) on the larger one"
  }
}

/// What the program runs to delete ten old notes, beside so many that stay.
func whatDeletingTenRuns(besideNotes count: Int) async throws -> [StatementThatRan] {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let db = try SQLiteDatabase(path: folder.appending(path: "test.db").path, file: .mustBeNew)
  try await makeNotes(old: 10, new: count, in: db)
  let statements = try await statementsThatRan(on: db) { try await deleteOldNotes(in: db) }
  _ = await db.close()
  return statements
}

let small = try await whatDeletingTenRuns(besideNotes: 100)
let large = try await whatDeletingTenRuns(besideNotes: 10_000)
let lines = grown(from: small, to: large)
#expect(lines.isEmpty, "\(lines.joined(separator: "\n"))")
```

- The room of one half is for what grows a little with no fault. A read or a write of a row by its key takes the same steps in a
  table of any size, as SQLite goes down the tree in one step, however deep it is. A full-text index takes some more: it writes more
  pages as it makes one piece out of several, and so now and then a small write costs much. Compare such a part over many writes,
  and not over one.
- **What a full-text index writes can show in another statement of the same transaction.** The index keeps the words in memory, and
  the statement that wrote into it shows what it writes at the commit. But a later `tx.insert`, an UPDATE or an INSERT of several
  rows, or a change of the schema has SQLite write them before that, and then shows the index's work as its own, also where it is of
  another table: `grown` names it, and not the write into the index. So give the write into the index a transaction of its own in
  such a test, or compare the sum of the steps of all statements at the two sizes, `statements.reduce(0) { $0 + $1.steps }`.
- A number of steps is not written into a test: another release of SQLite can take others for the same work.
- Use both. The steps show no `SELECT count(*)` of a whole table, which is one step and has a `SCAN` in its plan. What
  neither shows, as a DELETE of all rows of a table and what a full-text index reads, stands in the documentation of `steps`.
  The pages that a commit writes are in no steps: `db.pagesWritten()` counts them.

## What it refuses, and when

The package is made so that a mistake is refused as early as it can be, by words that name the fix.

The compiler refuses:

- an `await` inside a write or a read (the body is synchronous), and so a write or a read nested in another;
- the transaction value leaving its body: captured by a `Task`, kept in a variable outside, or returned;
- a `String` given where SQL is asked, as a statement or as a part joined with `\(sql:)`: a statement is a `SQL`
  value, made from a string literal (kept in a constant as `let q: SQL = "…"`);
- a value of a type outside the closed set (Int64, Int, Double, Bool, String, Data, Date, SQLiteValue, an Optional of
  one) interpolated into SQL or read from a row, a list `[Int64]`, `[Int]` or `[String]` being interpolated too: the set has
  no way in for a type of your own, which goes through its `rawValue`;
- `execute` or `insert` inside a read.

Each of these is a planted file in the tests that must not compile.

A value interpolated into a `SQL` literal becomes a parameter, never text, so no value can change what a statement
is. This holds for what is written by accident: `SQL(trusted:)` takes a `String` the program built itself, and is the
one place to look when asking where SQL could come from outside a literal.

At run time, before SQLite runs anything, a call is refused when

- it is a `read`, a `write`, a `writeWithoutForeignKeys` or a `vacuum()`, and a file of the database was lost or a call
  has met a damaged one: no body runs, and nothing is rebuilt ("Use" above says what ends that);
- it holds no statement, or more than one;
- it would begin or end a transaction, change its connection (a `PRAGMA` that sets, `ATTACH`, a temporary table, view or
  trigger), or copy the log (`PRAGMA wal_checkpoint`);
- a read's statement would write;
- a statement in the closure of `forEachRow` would change a table that the closure's rows are read from,
  or any table where a PRAGMA gives the rows;
- `execute` is given a statement that returns rows, or `rows` one that can return none (no SELECT and no RETURNING: a
  `DELETE … RETURNING` that deletes nothing gives an empty list);
- a value was interpolated where SQLite takes no parameter (inside quotes, where a pattern is written `LIKE '%' ||
  \(term) || '%'` instead, or in a name's place), or as a whole term of an `ORDER BY`, `GROUP BY` or `PARTITION BY`, the
  first or a later one, where it would be a constant that orders nothing;
- a list stands in parentheses beside an operator that takes one value there, where SQLite would use its first element
  alone: right after `=`, `==`, `<>`, `!=`, `<`, `>`, `<=`, `>=`, `IS`, `IS NOT`, `IS DISTINCT FROM`, `IS NOT DISTINCT FROM`,
  `LIKE`, `GLOB`, `MATCH`, `ESCAPE`, `BETWEEN` or `AND`, as in `"id" = (\(ids))`, or right before one of these but `ESCAPE`
  and `AND`, or before `IN`, as in `(\(ids)) = "id"`. `"id" IN (\(ids))` and `"id" NOT IN (\(ids))` take them all.
  `(\(ids)) IS NULL`, which asks whether the list is empty, is taken, after an `AND` too;
- `value`, `oneValue` or `values` is given a statement of more than one column. Where a table gained a column since a
  `SELECT *` of it was prepared, the refusal comes once SQLite has begun to read; a statement that writes is refused before
  it writes, always;
- the statement has a parameter written by hand (`?`, `?1`, `:name`): its parameters are the values interpolated and
  no others;
- `insert` is given an INSERT whose rowid SQLite does not give back, and the error's words name the way for each:
  into a WITHOUT ROWID table (a RETURNING of its key, read with `row`), a view (insert into the table it shows), a
  virtual table such as an FTS5 index (`execute`, then `SELECT last_insert_rowid()`), or a table with columns named
  `rowid`, `_rowid_` and `oid` (rename one);
- its text holds a NUL, an interpolated `Double` is NaN, or an interpolated `Date` lies outside the years 1601 to
  9999.

As the body of a `read`, a `write` or a `writeWithoutForeignKeys` ends, before the commit, the call is refused where a
file of the database is lost by then or damage was met, whether the body returned or threw, and where the system does
not say whether a file is lost. All is rolled back, no value reaches the caller, and a body that caught an error changes
nothing in it.

After the statement ran, a call is refused as below. A statement that writes has changed its rows by then. Where the
error leaves the body, all is rolled back, and a body that catches it and goes on commits the rows, so let it leave: the
error's words say so of a statement that writes, and of one that wrote no row itself that a trigger can have written
some. A row can also be read after its transaction was committed, where the body returned it. Then a missing column and
a value of another type are told as below too, and nothing is rolled back. It is refused when

- `row`, `value`, `oneValue` or `insert` finds a second row, `oneValue` or `insert` none, or `oneValue` a NULL;
- a table, view or trigger written `temp.name` turned out temporary (its write commits nothing);
- a column read is no column of the result or the name of several, or does not hold the type asked for (the error
  names the column and the SQL);
- a TEXT value is not UTF-8 (its bytes are read as `Data` through `CAST(… AS BLOB)`).

## Update SQLite

The package carries SQLite whole: the amalgamation's `sqlite3.c`, `sqlite3.h` and `shell.c`, built by SwiftPM with the
options `Package.swift` states, so nothing is needed from the system. NOTICE names the release, where the files came from
and their hashes.

Fixes of SQLite's own that no release has yet can be in them: each is one check-in of SQLite's, a patch in
`Sources/CSQLite/patches` whose head has its page on sqlite.org, what it mends in SQLite's words, and the CVE where it has one.
Nothing else differs from the release. SQLite's own answers name the release alone: `SELECT sqlite_version()` and
`SELECT sqlite_source_id()` say nothing of the patches, and a scanner that goes by them reports a CVE that a patch here
mends. What is carried beside the release is read in the NOTICE of the package's version that a program is built with: it
names each patch.

`scripts/update-sqlite.sh` takes the release sqlite.org's download page offers, checks the zip's SHA3-256 against the
one the page prints, puts the patches in, and rewrites the source files, NOTICE and the version the tests pin. Where a patch
does not apply it changes no file and names the patch: a release that has the change already asks for the patch to be
deleted, with what its head says goes with it, and any other for it to be made anew. Then run `one-gate test`: the tests say
what the new release changed (its version, its compile options).

`scripts/upstream-check.sh` says whether a newer SQLite is out and which vulnerabilities OSV knows for the release
carried, those that a patch mends apart from the others.

## License

SQLite is in the public domain, and so are this package's own files (NOTICE).
