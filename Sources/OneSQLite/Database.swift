public import Foundation

/// What the caller expects at the path it opens. Never left unsaid: a path written wrong would be an empty database.
///
/// Each of the three throws `SQLiteError.logWithoutDatabase` where the file is missing or empty and a log (`-wal`) that is
/// not empty stands beside it, and leaves the log as it was: it may hold the last writes of a database that was there.
public enum SQLiteFile: Hashable, Sendable {
  /// No file there: `SQLiteError.noFile`, and none is made. An empty one: `SQLiteError.emptyFile`, and no database is
  /// made in it. The same for a first start that was cut short, whose file and journal do not stay: see `SQLiteError.emptyFile`.
  /// What is no file on disk (a folder, a pipe, a device), or what SQLite cannot open: `SQLiteError.cannotOpen`.
  case mustExist
  /// Anything there: `SQLiteError.fileExists`, and it is not touched; but a file of no bytes beside a log that is not empty is
  /// `SQLiteError.logWithoutDatabase`, as above. Of two processes making one, the second is refused. By a path that ends in `/`
  /// what is there is not touched either, and the error is what the system answers to such a path, which can be another: Linux
  /// says of each that it is a directory, and that is `SQLiteError.cannotOpen` with the code 14, also where nothing is there.
  /// Where the file is made, a journal (`-journal`) left at the path is deleted. None is made where SQLite could not use what is beside
  /// the path, as a folder at its path with `-wal` after it: `SQLiteError.cannotOpen`, whose words name that.
  case mustBeNew
  /// A database there is opened. Where no file is, or an empty one, a new database is made, and a journal (`-journal`) left
  /// beside it is deleted. An empty file may be a database's that was emptied: see `SQLiteError.emptyFile`.
  /// What is no file on disk (a folder, a pipe, a device), or what SQLite cannot open: `SQLiteError.cannotOpen`.
  case madeIfMissing
}

/// Which of the calls that wait for the one writer a `write` goes before. It never stops or interrupts the one under way, and one
/// that waits for another program's lock is under way, as long as its caller waits for it.
public enum SQLiteWriteTurn: Hashable, Sendable {
  /// After every call that waits for the writer already. `writeWithoutForeignKeys`, `vacuum()`, `emptyWriteAheadLog()` and
  /// `pagesWritten()` always wait so.
  case ordinary
  /// Before every `ordinary` one that waits, also one that was called long before, and after those of this same turn that wait
  /// already.
  ///
  /// It is for a write that a person waits for, as at the press of a button, where a program has many others under way. **The
  /// ordinary ones wait without end where writes of this turn come without a pause**: nothing takes one of them out of its turn
  /// for having waited long. So work that comes by itself, as from a queue or a timer, is `ordinary`.
  ///
  /// **It does not see what the writes that it goes before will write.** One that deletes a row which a waiting write inserts
  /// changes 0 rows, with no error, and the row is there afterwards. Where it depends on one of them, await that one first.
  case beforeOrdinaryWritesThatWait
}

public final class SQLiteDatabase: Sendable {
  let writer: Lane
  let readers: Lane
  let closing: Closing
  private let damage: DamageMet
  /// Internal for the test of what a call costs, which counts the looks.
  let losses: LossMet
  /// The path of its log, for the words of `damageMet`.
  private let log: String
  /// The longest that the open and each later call wait for a lock that another connection holds: the `busyTimeout` given
  /// to the open, kept as given where it is zero or less, or the package's own `busyTimeoutLeftOut` where none was given: this
  /// property reads the wait there is.
  ///
  /// `PRAGMA busy_timeout` does not tell it: it reads 0 in every body, as SQLite knows that number only of its own way to
  /// wait, and each connection here waits by a handler of the package's.
  public let busyTimeout: Duration

  /// How many reads run side by side: a further `read`, `writeCopy(to:)` or `lostFiles()` waits until one of them ends. Each open
  /// has the same number, and none can be given another. For a test that has every reader busy, and for a program that asks each
  /// of them.
  public var readerCount: Int { readers.threadCount }

  /// Blocks the caller while it opens the file. One that throws after `.mustBeNew` or `.madeIfMissing` made the file
  /// leaves it there, empty or as a database with no table. What stands beside the path is looked at before the file is made.
  ///
  /// Two databases of one process can be open on one file. The open is refused in two cases:
  /// - The log or the `-shm` file beside the path is of a database that this process has open on **another** file, as where that one's was moved
  ///   away and a new one put at its path: SQLite would write the rows of that log into the file at the path.
  /// - This process has the very file open, and its log is not the one beside the path, as where the log was deleted: SQLite would write into two
  ///   logs, and neither would have every row.
  ///
  /// The error is `SQLiteError.filesAreLost` with the step `.open`, or `SQLiteError.cannotOpen` where the database that is open has lost no file. What
  /// is wrong with the file at the path itself is said first, by the errors that an open has for it without another database: `logWithoutDatabase`,
  /// `emptyFile`, `noFile`, that the file is no database, and the code 522 of SQLite where the deleted log had rows. The open changes no file. It can
  /// leave one that is empty: a log at the path of a deleted one, and a file at a path from which the file was taken while it looked. It does not see
  /// what another program has open.
  ///
  /// Where a `SQLiteDatabase` with files beside the path is being closed, the open waits for the end of that, also longer than `busyTimeout`.
  ///
  /// The database has a thread for each of its five connections, each with a stack of 8 MB of address space, until it is
  /// closed. Where the system gives one of them no thread, the open throws `SQLiteError.cannotOpen` with its reason.
  ///
  /// `busyTimeout` is how long this open, and each later call, waits for a lock that another connection holds: the package's own
  /// `busyTimeoutLeftOut` where it is left out, which `busyTimeout` of the open database then reads, and zero or less waits for none. Past
  /// it the open throws `SQLiteError.cannotOpen` with a failure of the code SQLITE_BUSY (5), and a call `SQLiteError.busy`; the words of
  /// both name the wait. For `emptyWriteAheadLog()` each read of this database that has begun counts as such a lock, also one that takes
  /// its rows from the file alone. SQLite's own tries for the log's index, some ten seconds, heed no `busyTimeout` (README, "Use").
  public convenience init(
    path: String, file: SQLiteFile, busyTimeout: Duration = SQLiteDatabase.busyTimeoutLeftOut
  ) throws(SQLiteError) {
    try self.init(
      path: path, file: file, readers: Self.readersOfEachOpen, busyTimeout: busyTimeout)
  }

  static let readersOfEachOpen = 4

  /// The wait of an open that names none, and of the package's own connections.
  @usableFromInline static let busyTimeoutLeftOut: Duration = .seconds(10)

  init(path: String, file: SQLiteFile, readers readerCount: Int, busyTimeout: Duration)
    throws(SQLiteError)
  {
    let watch = WatchOfThisThread.takeOff()
    defer { watch.putBack() }
    let writing = try Connection(writing: path, file: file, busyTimeout: busyTimeout)
    // as the connection has it, not as it was given here, so that what is read is what is waited
    self.busyTimeout = writing.busyTimeout
    // apart from here to the lanes, and in no call together: the compiler then sees that each lane is given what no other has
    var reading: [Connection] = []
    do throws(Refused) {
      do throws(SQLiteError) {
        for _ in 0..<readerCount {
          reading.append(try Connection(reading: path, busyTimeout: busyTimeout))
        }
      } catch {
        throw .by(error)
      }
      // each opened the file by the path, one after the other. Asked of all once the last has: a file put there meanwhile, and
      // one that was there for a time only, is then another than some connection's
      let files = [writing.itsFile] + reading.map(\.itsFile)
      // no reader reads before that: beside another file SQLite could write a journal into it, or its log
      let gone = files.filter { !$0.isStillThere }
      if let one = gone.first(where: \.isAnswered) ?? gone.first {
        throw .asItWasReplaced(one.unlike)
      }
      guard files.allSatisfy({ $0.path == files[0].path }) else { throw .asItWasReplaced(.link) }
      for reader in reading {
        do throws(SQLiteError) { try reader.openLog() } catch {
          throw .byAFirstRead(reader.refusalToOpen(path, for: error))
        }
      }
      // the file is in WAL by here, so the writer has both open, whatever journal the file had before. One that it did not find at
      // its path was gone before the look, and the `-shm` file, one for all connections of the process, was then found by none
      let logs = [writing.itsLog] + reading.map(\.itsLog)
      let notAnswered = [writing.notAnsweredAsItWasNoted] + reading.map(\.notAnsweredAsItWasNoted)
      if !logs.allSatisfy({ $0 != nil && $0 == logs[0] }) {
        // no `||` or `&&`, by which the compiler takes the connections of both lanes for used together
        let byAnotherNumber =
          [writing.hasTheLogAtThePathByAnotherNumber]
          + reading.map(\.hasTheLogAtThePathByAnotherNumber)
        if !byAnotherNumber.allSatisfy({ $0 == true }) {
          let isAnswered = Self.areUnlike(logs, but: notAnswered.map { $0.contains(.log) })
          throw .asItWasReplaced(
            Connection.Unlike(.log, isAnswered: isAnswered && byAnotherNumber.contains(false)))
        }
      }
      let sharedMemories = [writing.itsSharedMemory] + reading.map(\.itsSharedMemory)
      guard sharedMemories.allSatisfy({ $0 != nil && $0 == sharedMemories[0] }) else {
        let isAnswered = Self.areUnlike(
          sharedMemories, but: notAnswered.map { $0.contains(.sharedMemory) })
        throw .asItWasReplaced(Connection.Unlike(.sharedMemory, isAnswered: isAnswered))
      }
      writing.noteItsFileIsKnown(as: files[0])
      for (reader, its) in zip(reading, files.dropFirst()) { reader.noteItsFileIsKnown(as: its) }
    } catch {
      throw Self.refusal(path, for: error, closing: writing, and: reading)
    }
    damage = DamageMet()
    losses = LossMet()
    log = writing.ownLog
    writing.tellOfDamage(to: damage)
    writing.noteLosses(in: losses)
    for reader in reading {
      reader.tellOfDamage(to: damage)
      reader.noteLosses(in: losses)
    }
    let place = EndsOfDatabases.Place(given: path, own: String(log.dropLast("-wal".count)))
    let lanes = (writer: Lane([writing], notingTheEndOf: place), readers: Lane(reading))
    do throws(ThreadRefused) {
      try lanes.writer.start(named: "sqlite writer")
      try lanes.readers.start(named: "sqlite reader")
    } catch {
      let refused = Connection.refusedForWantOfAThread(
        path, reason: error.reason, threads: 1 + readerCount, busyTimeout: busyTimeout)
      throw Self.refusal(
        path, for: .by(refused), closing: lanes.writer.takeBack()[0], and: lanes.readers.takeBack())
    }
    (writer, readers) = lanes
    closing = Closing(writer: lanes.writer, readers: lanes.readers)
  }

  /// Whether the numbers that the connections of an open noted of a file are against it also without those for which the system did not
  /// answer, `notAnswered`: one found none there, or two found two.
  private static func areUnlike(_ found: [FileIdentity?], but notAnswered: [Bool]) -> Bool {
    let answered = zip(found, notAnswered).filter { !$1 }.map(\.0)
    return answered.contains(nil) || Set(answered).count > 1
  }

  /// Why an open goes no further. Its words wait for what became of the writer's log, which is asked once, at its end.
  enum Refused: Error {
    /// Whatever became of the log: a reason that is not in what the file holds, as a connection reads that at its first read alone.
    case by(SQLiteError)
    /// What a reader said at its first read, or the writer of a file that is empty. It counts only where the writer's log is at
    /// its path. A reader without that log misses each page that was in it, so its word that the file is no database or is damaged
    /// may be of the loss alone, and the writer has rows of which it says nothing.
    case byAFirstRead(SQLiteError)
    /// What the writer's own checks found with its log open: that the file is damaged or no database. The error is told where that
    /// log is at its path, and SQLite's failure in it, which says so, forbids a copy of a log that is lost.
    case byTheWritersFirstRead(SQLiteError, SQLiteFailure)
    /// Not all connections have the file at the path, or have it and not all one of what is beside it, or the writer did not find
    /// at its path what it has open there.
    case asItWasReplaced(Connection.Unlike)

    /// What a connection's own checks found, before any other is asked.
    static func byTheOwnChecks(_ error: SQLiteError) -> Refused {
      guard case .cannotOpen(_, _, let failure) = error else { return .byAFirstRead(error) }
      return failure.isNotADatabase || failure.isCorrupt
        ? .byTheWritersFirstRead(error, failure) : .by(error)
    }
  }

  /// Closes all that the open had opened, which is the writer alone where its own checks refuse it. Returns the error of the open,
  /// which says what became of a writer's log that was lost.
  static func refusal(
    _ path: String, for refused: Refused, closing writer: Connection, and readers: [Connection]
  ) -> SQLiteError {
    // the one look by which all that follows goes: by two of them a log that goes in between would be there for the first and
    // lost for the second, and the refusal would tell of both. On every way out: the writer may be the last to have a log that is
    // gone from its path, and its close copies none
    let foundWrong: SQLiteFailure? =
      if case .byTheWritersFirstRead(_, let failure) = refused { failure } else { nil }
    let log = writer.logAtTheEnd(unless: foundWrong)
    // its close would copy its log into the file and delete the log by its path, and what is there by now can be the log
    // of another file, with the only copy of its last writes. The readers close before it, and only the last one to close
    // does either
    writer.setCopiesLogOnClose(false)
    let refusal =
      switch refused {
      case .by(let error): writer.refusal(path, by: error, log: log)
      case .byAFirstRead(let error), .byTheWritersFirstRead(let error, _):
        if log.isNotLost {
          writer.refusal(path, by: error, log: log)
        } else {
          writer.refusalAsItsFileWasReplaced(path, as: .log, log: log)
        }
      case .asItWasReplaced(let unlike):
        writer.refusalAsItsFileWasReplaced(path, as: unlike, log: log)
      }
    for reader in readers { reader.close() }
    writer.close()
    return refusal
  }

  /// Without `close()` it closes itself, on its own threads and some time after this returns. `close()` says what a database that is let go
  /// does, also where a file of it is lost or damaged.
  deinit {
    writer.close()
    readers.close()
  }

  /// Closes the database where none of its files is or was lost, and returns `SQLiteClose.closed`: the calls already made run first,
  /// later ones throw `SQLiteError.closed`, and the file is no longer open here once this returns.
  ///
  /// **Where a file is lost it closes nothing.** SQLite would copy the log that it has open into the database's file and delete by
  /// its path what is there, a log of another program too, and this program may be the last to have the rows. So once the calls
  /// made before have run it looks, on the writer's thread, as `db.lostFiles()` does, and returns
  /// `SQLiteClose.stillOpen(lossMet:)`, with the database open as before and nothing copied or deleted. **It does so also where every
  /// file is at its path again**, once any look has found one lost, its own or that of another call: see `lossMet`. What `db.lostFiles()`
  /// does not tell, as a file that was written over in its place by `cp`, this does not tell either: see there. A call that is
  /// made while it waits and looks throws `SQLiteError.closed`, also where the database then stays open.
  ///
  /// **It waits for the calls made before for as long as they take**, and refuses every other one meanwhile, a `writeCopy(to:)` too.
  /// `close(waitingAtMost:)` waits no longer than it is told.
  ///
  /// **A later call on a database that is closed returns `closed` again.** One after a close that left it open looks anew, and answers by
  /// what is known then: the losses that were met until then, whatever it finds, and that the system did not answer only for as long as it
  /// does not. So a test that wants to know whether a database is closed asks by this call, which closes it where nothing is against that.
  ///
  /// **Nor does it close anything where a call has met a damaged file**, one that it waited for too: it returns
  /// `SQLiteClose.stillOpenAsAFileIsDamaged`, with nothing copied or deleted. `emptyWriteAheadLog()` says what counts as that and how long it
  /// holds. It returns this also where a file is lost besides, as the program writes no copy at first then: `lossMet` has the loss, as it looks
  /// for lost files here too.
  ///
  /// The writer closes last, and SQLite then copies the log (the `-wal` file) into the database file and removes it, so that
  /// the file alone is the whole database. It does so only where nothing else has the file open, neither another program nor
  /// another `SQLiteDatabase` of this one, and where the copy can be made. Otherwise, as on a full disk, the log stays and may
  /// hold the last committed writes, and nothing tells the caller; none is lost, as the next open reads both. Before a copy of the
  /// file alone, call `emptyWriteAheadLog()`, which throws where it cannot copy the log, and then this, with no write of any
  /// program from the first until the copy is made: one may be in the log alone again.
  ///
  /// Each connection looks once more right before SQLite closes it, and SQLite copies and deletes nothing for one that finds a
  /// file lost. What stays is this:
  /// - a file that is lost in the microseconds between a connection's look and SQLite's own work is not seen: SQLite can then copy
  ///   the log into the file, or delete a log that was put at the path in that moment;
  /// - one that is lost after the first look and before the last connection closes is met by a connection alone:
  ///   `SQLiteClose.takesNoCallsAndKeepsItsFilesOpen` is returned, no call is taken any more, and the connection that writes stays open
  ///   with its files until the process ends, as of a database that is let go. Damage that is met then, and a look that the system
  ///   does not answer, do the same.
  ///
  /// **A database that is let go without a call of this closes itself**, some time after its last reference goes. Where a file is lost
  /// then, or a look has found one lost before, or a call has met a damaged one, nothing is copied or deleted, and the connection that
  /// writes stays open until the process ends, so that a file or a log that was deleted is not gone before: on Linux it stands under
  /// `/proc/<pid>/fd`. No call reaches that connection, so what stood in the memory of the database alone is gone. A line on the standard
  /// error of the process says so, with the files and the address of the steps, as no caller is there to be told. **It says nothing where
  /// the last close that looked gave its caller all that is known by then**, the losses, the damage, or that the system did not answer: the
  /// program has its own words for it then, and what stays open stays so all the same. A loss that is met after that close, a file that
  /// is found back, or a look that the system does not answer after it has answered one since, is said. Each such database keeps a few files
  /// open: a test that deletes its files closes it first, or calls `closeGivingUpLostFiles()`.
  ///
  /// **A file that was written over in its place, as by `cp` of a backup, no close can tell.** By what the file itself holds it cannot be
  /// told: an older copy of a database often has the same first page, with the same counters, and the same length. By its time neither:
  /// another program's SQLite that copies the log into the file changes it as well. So where no call has come upon the damage the close
  /// writes the log into such a file, and a row that the memory of this database alone still had is gone. A program that copies a backup
  /// over a database ends each program that has it open before.
  ///
  /// **Several closes at once are one**: a call that finds another under way joins it, and is given its answer.
  public func close() async -> SQLiteClose { await closing.close(within: nil) }

  /// `close()`, that waits for the calls made before no longer than `bound`: where one of them, a read or a write, still runs or waits for its
  /// turn then, it returns `SQLiteClose.stillOpenAsCallsRun`. Nothing was looked for, closed, copied or deleted then, and the database takes calls
  /// again: a program whose read hangs can still write a copy, and closes later.
  ///
  /// The bound is of that wait alone. Once the calls have ended, the look and the close go to their end, however long the copy of the log
  /// takes, and the answer is what `close()` gives. A bound of zero or less only asks: it closes where no call is under way.
  ///
  /// It stops no call. While it waits every other call throws `SQLiteError.closed`, as with `close()`. Where several closes wait at once each has its
  /// answer at its own bound, and **the database takes calls again once none waits any more**: a caller that was answered can find it
  /// refusing for as long as another close waits, which for a `close()` is as long as the calls take.
  public func close(waitingAtMost bound: Duration) async -> SQLiteClose {
    await closing.close(within: ReadLimit(bound))
  }

  /// Closes the database also where a file of it is or was lost or a call has met a damaged one, and copies and deletes nothing then: what
  /// is at its paths stays as it is, a log beside its file too, which the next open reads with it. **What only this program had is gone**:
  /// the rows in a file or a log that was deleted, and those in its memory alone. So it is for a database whose rows were saved, by the
  /// steps that `SQLiteClose.stillOpen` names, or are not wanted, as in a test. Where nothing was lost or damaged it is what `close()` is.
  ///
  /// **It returns what it gave up**: why the log was neither copied nor deleted, as the connection that writes found it last, and nil where
  /// nothing was against a `close()`. Who calls this has decided before, so the answer can be dropped. A later call returns the same again.
  ///
  /// The calls already made run first, without a bound, and later ones throw `SQLiteError.closed`. Where another close is under way the files are
  /// given up all the same, and both return once the database is closed, a `close(waitingAtMost:)` at its bound where that comes before.
  /// It comes too late only for a connection that writes and has looked by itself by then, after a `close()` whose first look found nothing
  /// lost: that one stays open, the `close()` returns `SQLiteClose.takesNoCallsAndKeepsItsFilesOpen`, and this the reason in it.
  @discardableResult
  public func closeGivingUpLostFiles() async -> SQLiteReasonToKeepTheLog? {
    await closing.closeGivingUpLostFiles()
  }

  /// One IMMEDIATE transaction, rolled back when `body` throws. Writes run one at a time: in the order called, but that one
  /// with the turn `.beforeOrdinaryWritesThatWait` goes before those that wait and were called without it. That is for a write
  /// that a person waits for: where such writes come without a pause, the ordinary ones wait without end. The priority
  /// of the caller's task changes nothing.
  ///
  /// Synchronous, so nothing is awaited while the write lock is held. Cancelled before `body` starts, also while the write
  /// waits for another program's lock: `CancellationError` at once, and `body` never runs. Once started, it runs to its end.
  ///
  /// A write that waits for another program's lock is under way: until that wait is over, by the lock or by the end of the
  /// `busyTimeout`, every other write waits behind it, whatever its turn. Where its caller is cancelled it lets go of that wait, within about a
  /// tenth of a second, and the next one has its turn. Only where SQLite makes its own tries for the log's index, which last some ten seconds, as
  /// where a program was stopped in the middle of a commit, does it go on to their end.
  ///
  /// `body` runs on the writer's thread, outside the caller's task: a `@TaskLocal` has its default value there and
  /// `Task.isCancelled` is false. Read either before the call, into a constant `body` captures.
  ///
  /// **Once a file of the database was lost or a call has met damage, no write is confirmed**, as what is written then can be gone with the end
  /// of this program. It goes by `lossMet` and `damageMet`, and by nothing else, for every database, and there is no way to switch it off:
  ///
  /// - Where one of them has something as the call is made, as its turn comes, or once the transaction has begun, the call throws and `body` does
  ///   not run. That asks the system nothing, and a wait for another program's lock ends by it too, as by a cancel.
  /// - As `body` ends, by a value or by an error, the call makes the one look of `tx.lostFiles()`. Where a file is lost, where one was lost
  ///   before, where any call has met damage by then, or where the system does not answer, the call throws and nothing that `body` wrote is kept.
  ///
  /// It throws the damage where both are known, and otherwise the loss: `SQLiteError.failed` whose failure has `isOfDamagedFiles`, or
  /// `SQLiteError.filesAreLost`, with the step `beginWrite` where `body` did not run and `commit` where it did; or what `lostFiles()` throws,
  /// where the system alone is at fault, and the next call can go through then. **An error that `body` threw is not told in these cases**, as
  /// what was read in such a database is no answer: a body that finds no row and throws that it found none would have its caller take the lack
  /// for a fact. The error of a statement that met the damage alone stays, as it names the statement. That a `body` catches such an error changes
  /// nothing: the call throws.
  ///
  /// A program that gets one of the two does not try again. README's "Watch the files of an open database" says what it does. After a loss
  /// `forgetLossMetOnAPersonsWord(_:)` alone lets writes go through again, and after damage a new open alone. The rows are read until then by
  /// `readToRescueRowsByTheWriter(_:)` and `readToRescueRows(_:)`.
  ///
  /// What is left: a file that is lost between that look and the commit, or after it, is found by the next call. SQLite copies the log into the
  /// file at some commits, and damage that it meets there is thrown by the next call too, as the write is committed by then and this one returns.
  ///
  /// The look is one question to the system for each of the three paths and one for the length of the file.
  @discardableResult
  public func write<T: Sendable>(
    turn: SQLiteWriteTurn = .ordinary, _ body: @Sendable (SQLiteWriteTx) throws -> T
  ) async throws -> T {
    try await writer.perform(turn: turn, in: Self.writing, unless: refusalOfAWrite) { connection in
      try Self.write(on: connection, body)
    }
  }

  private var refusalOfAWrite: RefusalByItsFiles {
    RefusalByItsFiles(
      damage: damage, losses: losses, busyTimeout: busyTimeout, log: log, begin: .beginWrite,
      end: .commit)
  }

  private var refusalOfARead: RefusalByItsFiles {
    RefusalByItsFiles(
      damage: damage, losses: losses, busyTimeout: busyTimeout, log: log, begin: .beginRead,
      end: .endRead)
  }

  static let writing = Lane.Frame(
    begin: { try $0.control("BEGIN IMMEDIATE", during: .beginWrite) },
    commit: committing, undo: { $0.rollbackIfOpen() }, end: { _ in })

  /// One that fails (a deferred foreign key) leaves the transaction open, which the frame then rolls back.
  private static let committing: @Sendable (Connection) throws -> Void = {
    try $0.commit()
  }

  @available(
    *, unavailable,
    message:
      "a body is synchronous: inside it read and write with the tx it was given (tx.rows, tx.row, tx.execute), and await before or after the call"
  )
  public func write<T: Sendable>(
    turn: SQLiteWriteTurn = .ordinary, _ body: @Sendable (SQLiteWriteTx) async throws -> T
  ) async throws -> T {
    fatalError("unavailable")
  }

  /// For a migration that rebuilds a table others reference: foreign keys are not enforced while `body` runs, so a
  /// DROP deletes no child row; every reference is checked before the commit. Otherwise as a `write` of the turn `.ordinary`, in what it is
  /// refused by too: one of the other turn goes before it while it waits. The references are checked where the look at the end of `body` found
  /// nothing lost and no damage is known, and the call looks once more after that check, which reads every row that has a reference.
  @discardableResult
  public func writeWithoutForeignKeys<T: Sendable>(
    _ body: @Sendable (SQLiteWriteTx) throws -> T
  ) async throws -> T {
    try await writer.perform(in: Self.writingWithoutForeignKeys, unless: refusalOfAWrite) {
      connection in
      try Self.write(on: connection, body)
    }
  }

  private static let writingWithoutForeignKeys = Lane.Frame(
    begin: {
      try $0.stopEnforcingForeignKeys()
      try writing.begin($0)
    },
    check: {
      let violations = try $0.foreignKeyViolations()
      guard violations.isEmpty else { throw SQLiteError.foreignKeyViolations(violations) }
    }, commit: committing, undo: writing.undo, end: { $0.enforceForeignKeys() })

  /// Rebuilds the file to the size its rows need, with SQLite's VACUUM. Returns whether the file has its new size
  /// already: not while a read under way still needs the log, and then a later write brings it. Needs free disk
  /// space of about the file's size; the `-wal` file keeps its size until `emptyWriteAheadLog()` cuts it or `close()` removes it,
  /// which neither does once a loss or damage was met.
  ///
  /// The rowids of a table without an INTEGER PRIMARY KEY may change. A full-text index whose `content=` is such a table then
  /// gives other rows than were found: give the table an INTEGER PRIMARY KEY, or rebuild the index.
  ///
  /// It waits among the ordinary writes, so a `write` with the turn `.beforeOrdinaryWritesThatWait` goes before it while it
  /// waits. Cancelled until its turn comes, it throws `CancellationError` and rebuilds nothing. After that it runs to its
  /// end, its wait for another program's lock included, and its caller waits for that: SQLite waits and rebuilds in one call.
  ///
  /// **Where a file of the database is lost, or a call has met a damaged one, it rebuilds nothing and throws**: it looks for both as its turn has
  /// come, before it begins. For a lost file that is `SQLiteError.filesAreLost`, also where the file is back, as `lossMet` says, and for a
  /// damaged one `SQLiteError.failed`, as `emptyWriteAheadLog()` says of it, each with the step `vacuum`. Where the system does not answer the
  /// look it throws what `lostFiles()` throws.
  ///
  /// What happens after that look, as while this waits for another program's lock, does not keep it from rebuilding. Of a file that is deleted,
  /// moved or replaced then it sees nothing: SQLite copies the rebuilt database into the file that it has open, this returns as ever, and the
  /// next call is refused. Where the file is emptied then, or the system does not say how long it is, SQLite copies nothing into it, the
  /// rebuilt database is in the log alone, and this returns false.
  ///
  /// Damage that the rebuild itself meets is thrown with the step `vacuum`, and nothing was rebuilt. Damage that is known only once the rebuilt
  /// database is committed is thrown with the step `vacuumCheckpoint`: the log has that database, and a part of it can be in the file too.
  @discardableResult
  public func vacuum() async throws -> Bool {
    try await writer.perform { connection in try connection.vacuum() }
  }

  /// Writes a copy of the whole database into a new file at `path`, by a connection that is open already. So it can also be
  /// called where the database's own file was deleted, moved, replaced by another or emptied, and no other program can open it
  /// any more: the copy has every row that a `write` confirmed, that of one which was committing as the file went too. The copy of a file that was deleted or moved has every row, but
  /// where one of the six things is so that are listed below.
  ///
  /// The copy is one file with no log beside it, and opens as `.mustExist`, with the `PRAGMA user_version` and the full-text
  /// indexes of the database. It has every write that returned before this call, and none that begins once the copy is under
  /// way: it is made by one of the four readers, so writes go on meanwhile, and the log is not emptied, as under a long read.
  /// The rowids of a table without an INTEGER PRIMARY KEY may change, as by `vacuum()`.
  ///
  /// Nothing may be at `path`, no empty file and no link either, nor at it with `-journal`, `-wal` or `-shm` after it, and its
  /// folder has to be there. It is a path as it stands, also where it begins with `file:` or has a `?` in it. The file is
  /// readable and writable for its owner alone, whatever the database's own file is.
  ///
  /// It returns once the copy and its entry in the folder are synced, as a commit is. **A file at `path` is a copy only once the call has
  /// returned**: a program killed meanwhile leaves a part of one there, which may open. Where the call throws `SQLiteError.cannotWriteCopy`
  /// it has taken away what it made, but for a copy that SQLite wrote to its end and whose folder the system could not sync: that one
  /// stays, and `SQLiteFailure.copyIsThereAlthoughTheCallThrew` is true. Some file systems, as of a network folder, sync no folder at all:
  /// the call returns there, and when the entry is safe is the file system's own affair.
  ///
  /// Where the file was emptied, or cut short, and the log does not hold every page that is gone, there is no whole copy to
  /// make, and the call throws. It looks for that first, and rows that this program has in its memory alone can still be read
  /// after it. It throws so too where a shorter database was written over the file in its place, by `cp`, and the reader that is to
  /// write the copy has the first page from before in its memory, by which its reads fail with `isCorrupt`.
  ///
  /// In every other case the reader that writes the copy lets go of what it has in its memory: a row of a file that was written
  /// over in its place, and has its length, can be gone by it. It is so too where a file is cut while the copy is written, and
  /// where so few pages are gone that they may all be free ones, which no copy needs, or where a part of the file is gone and the
  /// database was made by another program with `auto_vacuum`.
  ///
  /// It throws too where SQLite cannot make a table or an index again by its definition, as of one that another program made with
  /// less strict settings: `db.read` still gives the rows, or `db.readToRescueRows` after a loss or damage.
  ///
  /// Six things it does not know, and the
  /// copy can then lack rows, or hold wrong ones, or zeros in the place of a part of a long value, with no error and with an
  /// `ok` of `PRAGMA integrity_check`. README says how these are found, in step 2 of "Write copied rows into a backup":
  /// - the file, or the log, was written over in its place by something else than SQLite, or the log was cut: `cp` over a file
  ///   does both;
  /// - the file was cut short, and since then a write, `vacuum()`, `emptyWriteAheadLog()` or another program has copied the log into
  ///   it, so that it has its length again; or it was emptied, and another program has done so, which uses SQLite by itself or has the
  ///   version 0.29.0 or an earlier one of this package;
  /// - the open met the log or the `-shm` file of another database beside the file;
  /// - another file was put at the path while the log was beside it, which `lostFiles()` tells for as long as that file is there,
  ///   and another program opened that one: it can have written the log into it and have marked the log as written, so that the
  ///   rows which were in the log alone are read here from a file that never got them;
  /// - the log or the `-shm` file was deleted while the database was open here, which `lostFiles()` tells, and another program
  ///   has opened the path since: what it wrote may be missing, and each of the two may have written over the other's, or have
  ///   changed or deleted rows in the file. It stays so where the file is gone from the path later, which no later answer of
  ///   `lostFiles()` may show: a program remembers that the log or the `-shm` file was lost while the file was there.
  ///   A row of its own that a copy then lacks can still be read inside a `readToRescueRowsByTheWriter`, whose connection has it in its memory;
  /// - the file was moved or renamed, and another program opened it under the name or in the folder that it has now: it can have
  ///   changed or deleted rows in the file, which are in this program's memory alone then. No answer of `lostFiles()` tells it.
  ///
  /// Cancelled before a reader is free for it, it throws `CancellationError` and makes nothing. After that it runs to its end,
  /// and its caller waits for that: the copy is then there.
  public func writeCopy(to path: String) async throws {
    try await readers.perform { connection in try connection.writeCopy(to: path) }
  }

  /// Whether the files at the path are still those that are open here: each of the database's file, its log (`-wal`) and its
  /// `-shm` file that is not, in this order, and none where all is well.
  ///
  /// The `-shm` file holds no row, and is named as two programs with a different one each do not know of each other: a program
  /// that opens the path after it was deleted makes another, and each of the two can write over the other's commits.
  ///
  /// It is for a program that watches its own database, as another program can delete, move, replace or empty the files at any time. Each read
  /// and each write looks by itself as its body ends, and throws where a file is lost; a program that makes no call for a while learns of a loss
  /// by this alone. A program that opens the path then does not get this database, and what only this program has can be gone with its end: it
  /// takes no more work, and calls `writeCopy(to:)`, but not where a copy can lack rows, as after the loss of the log or of the `-shm` file
  /// alone: the call can cost rows then that the memory alone has. README has such a program, and what a person does then, under "Watch the files
  /// of an open database".
  ///
  /// It asks the system about the files, reads no row and waits for no write and no lock, so it can be called each second. It waits where all
  /// four readers have a read under way: `tx.lostFiles()`, which is asked inside a body, waits for none, and is for a body that looks before it
  /// does something that no rollback takes back.
  ///
  /// The files are told by their numbers and by the number of the volume that they are on. So one that was moved and put back is
  /// not lost, and one is where another disk was mounted over its own. One whose disk was away and is back is lost or not by the
  /// number that the volume has then: a folder that is mounted again can have the one from before, and a disk that was pulled out
  /// and put in again can have another, and each of its files is told as replaced then, though they are the same ones. The log and
  /// the `-shm` file cannot be missing by a close of another program, which leaves both while this one has the database open. These
  /// are not told:
  /// - a file, or a log, that was written over in its place, as by `cp`, or that was cut and has bytes left;
  /// - a file that was emptied, where another program has copied the log into it since, which uses SQLite by itself or has the version
  ///   0.29.0 or an earlier one of this package: it has bytes again, and pages may be missing. No call of this one copies the log there;
  /// - a log that was cut to no bytes by something else than SQLite, as `emptyWriteAheadLog()` leaves one so too;
  /// - a log or a `-shm` file that was put in the other's place in the moment between SQLite's open of it and the look at its
  ///   number, both while the database was opened: it is taken for its own. The database's file has such a moment for a file
  ///   of the same number alone, on another volume that is mounted in it. Where another file was at the path for that moment
  ///   and the right one came back, the volume is not looked at from then on, and the number alone tells;
  /// - what was lost before this open. So it is too with a `-shm` file that another database of the same process has open:
  ///   SQLite takes one such file for all connections of a process, and that one tells the loss;
  /// - a link in the path given to the open that was pointed elsewhere since: the paths are those of the files themselves. A link that
  ///   was put in the place of one of the three files is told, as `.replaced`, also where it leads to the very file; one in the place
  ///   of their folder that leads to that folder harms nothing, and is not.
  ///
  /// On macOS a FAT or exFAT volume gives a log of no bytes another number than it has with its first one. So on such a volume a
  /// log is not told as replaced where the one at the path has the same first bytes and the same length as the one that is open
  /// here, or where neither has a byte, and so no page to lose.
  ///
  /// It throws `SQLiteError.failed` with the step `lostFiles` and the code 1802 where the system does not answer: what is at the path of one of
  /// the three files, as a network's or a disk's fault of a moment has it (EIO, ESTALE, ETIMEDOUT), or how long the database's file is. The
  /// words name each path that was not answered, with what the system said of it. That alone is no loss, and a later call can have the answer.
  ///
  /// **It throws so also where the same look found another file lost**, as a list without the file that was not answered would be read as that
  /// one's being there. The words name what is known to be lost then, and the loss is remembered as any other: `lossMet` has it as this throws,
  /// with the file that was not answered. So a program that catches the error asks `lossMet` right then, and goes by it where it is not nil.
  ///
  /// That nothing is at the path, that a link there leads nowhere, and that this process may not search the folder are answers, and a loss:
  /// `.missing`.
  ///
  /// Cancelled before a reader is free for it, it throws `CancellationError`.
  ///
  /// The answer is what is so as it is asked. The database remembers each loss that it names, though the file is back a moment later: `lossMet`
  /// gives them, and says what the database does no more from then on.
  public func lostFiles() async throws -> [SQLiteLostFile] {
    try await readers.perform { connection in try connection.lostFiles() }
  }

  /// Which files of this database were found lost since its open, and nil where no look has found one. Each look notes what it finds before its
  /// call returns or throws, also where the caller was cancelled meanwhile: `lostFiles()`, `tx.lostFiles()`, the one as the body of a `read` or a
  /// `write` ends, those that `close()`, `vacuum()` and `emptyWriteAheadLog()` make, the one before SQLite begins the log anew, and that of each connection as it closes. So does a look that the
  /// system did not answer for each file: where it found one lost, or a loss was remembered as it began, `SQLiteLossMet.looks` has it with what
  /// it did not learn. Where it found none and none was remembered, nothing is noted, as nothing was lost that anybody knows of.
  ///
  /// It waits for nothing, asks neither SQLite nor the system, and changes nothing, so it can be asked from any thread and inside a body. **It
  /// makes no look**: a program that watches its files calls `lostFiles()`, and asks this after it. It stays the same after a close.
  ///
  /// **A file that is at its path again takes nothing away here**, as another program can have written into it while it was elsewhere, or beside
  /// it while the log was. So once this is not nil, and also where every file is found again:
  /// - `emptyWriteAheadLog()` copies and cuts nothing, and throws `SQLiteError.filesAreLost`;
  /// - `close()` closes, copies and deletes nothing, and returns `SQLiteClose.stillOpen(lossMet:)`; `closeGivingUpLostFiles()` closes the
  ///   database, and copies and deletes nothing either;
  /// - `vacuum()` rebuilds nothing and throws it too;
  /// - so do `read`, `write` and `writeWithoutForeignKeys`: none that is called from then on runs its body, as said at `write`;
  /// - a database that is let go stays open, as said at `close()`.
  ///
  /// `readToRescueRows(_:)`, `readToRescueRowsByTheWriter(_:)` and `writeCopy(to:)` go on. Whether a copy can lack rows by now is
  /// `SQLiteLossMet.aCopyCanLackRows`.
  ///
  /// Only `forgetLossMetOnAPersonsWord(_:)` takes it back.
  public var lossMet: SQLiteLossMet? { losses.met }

  /// Forgets what `lossMet` has, for a person who has found that nothing was lost. `judged` is the `lossMet` that the program showed them, kept
  /// from then on, and not one that is asked right before this call: that one can have a loss that they never saw.
  ///
  /// **It mends nothing and saves nothing, and a program never calls it by itself**, as at a start, in a loop or because `lostFiles()` is empty
  /// again: only where a person has answered, of each loss that `judged` names, that no other program had the files open or wrote at their paths
  /// while they were away. The program cannot find that out.
  ///
  /// It is for a folder that was shut for a while, by `chmod` for one: its three files are told as missing then, and are where they were.
  /// README's "Watch the files of an open database" has the steps by which a person finds out.
  ///
  /// **Where the person is wrong it costs rows.** The next `close()`, `emptyWriteAheadLog()` or write goes by the log of this program: it is
  /// copied over the pages that another program wrote, which can damage the file besides, and is then cut, deleted or written over, though it
  /// can be the last place that has the rows of this one.
  ///
  /// It looks first, as `lostFiles()` does. Where a file is lost at that moment it forgets nothing and returns
  /// `SQLiteForgetting.notForgotten(lostNow:)`. Where the system does not answer of each file it forgets nothing and throws what
  /// `lostFiles()` throws then, also where the same look found a file lost, which `lossMet` has by then.
  ///
  /// It forgets nothing either, though every file is back, and returns `SQLiteForgetting.lossFoundMeanwhile` with what `lossMet` has by now,
  /// where the person has not judged all of that:
  /// - a look of `lossMet` that names a lost file is not among those of `judged`. One in which the system did not answer of each file is another
  ///   than the whole one with the same loss. A look that came since and names no lost file is no loss, and holds up nothing;
  /// - a look found a loss once this call was made, as while it waited for its turn, also one that is the same as a judged one.
  ///
  /// What it cannot tell is the same loss met a second time between the showing and this call, as `lossMet` has each look once. So a person
  /// who took long to answer is asked once more whether anything was away since they looked.
  ///
  /// Where `lossMet` is nil and no file is lost there is nothing to forget, and it returns `SQLiteForgetting.forgotten`. After that answer the
  /// database is as one that never lost a file: reads and writes go through, the log begins anew, and `emptyWriteAheadLog()` and `close()` do
  /// what they do. A loss that is
  /// found later is remembered again. What `damageMet` has stays, and with it all that is refused by it.
  ///
  /// It waits among the ordinary writes. Cancelled until its turn comes, it throws `CancellationError` and forgets nothing.
  public func forgetLossMetOnAPersonsWord(_ judged: SQLiteLossMet) async throws
    -> SQLiteForgetting
  {
    let count = losses.lossesNoted
    return try await writer.perform { connection in
      try connection.forgetLossMet(judged, unlessALossWasNotedSince: count)
    }
  }

  /// What a call on this database met first of a damaged file, and nil where none has met one. `emptyWriteAheadLog()` says what counts as that,
  /// also where the caller was told nothing of it, and that nothing takes it away: once it is not nil it stays the same, after a close too.
  ///
  /// It waits for nothing, asks neither SQLite nor the system, and changes nothing, so it can be asked each second, from any thread and inside a
  /// body. It has the damage already as the call that met it throws, or as the body of that call catches the error. From then on `read` and
  /// `write` throw it, as said at `write`: this is for a program that asks between its calls, as each second. README's "Watch the files of an
  /// open database" says what one does that met damage.
  ///
  /// The error is thrown by no call. It is a `SQLiteError.failed` with the step `damageMet`, whose failure has `isOfDamagedFiles` and the code
  /// that was met. What a `read`, a `write`, an `emptyWriteAheadLog()`, a `vacuum()` or a `close()` refuses by it has words and a step of its
  /// own.
  ///
  /// **Nil does not say that the files are whole**: damage that nothing has read, and damage that another program alone has met, is not known here.
  /// Nor does it say that they are there, which `lostFiles()` tells.
  public var damageMet: SQLiteError? {
    damage.error(at: .damageMet, nil, busyTimeout: busyTimeout, log: log)
  }

  /// Copies the write-ahead log (the `-wal` file) into the database file and cuts the log to no bytes: neither file
  /// holds after it what the writes called before it deleted or replaced (a full-text index apart). It returns once
  /// that is done and synced, and throws where it is not.
  ///
  /// It waits among the ordinary writes, so a `write` with the turn `.beforeOrdinaryWritesThatWait` goes before it until its turn comes.
  /// Then it waits for the calls that the readers of this database have begun, a `writeCopy(to:)` too, and copies nothing before. Each
  /// `read` that has begun counts, also one that takes its rows from the file alone, as where the log had been emptied before: it can still
  /// meet damage. After them it waits for the reads and the writes of other connections, and for reads that began meanwhile out of the log.
  /// Every write waits behind it, once it copies those of other connections too; reads go on. A read, or another connection's write, that
  /// lasts past the `busyTimeout` of the open in either of the two waits ends it with `SQLiteError.busy`: call again. Cancelled until its
  /// turn comes, it throws `CancellationError` and empties nothing. After that it goes on to its end, its waits included, and its caller
  /// waits for that: SQLite waits and copies in one call.
  ///
  /// **Where a file of the database is lost, or a call has met a damaged one, it copies nothing, cuts nothing and throws.** So it does where a file
  /// was lost once and is at its path again, as `lossMet` says. For a lost file that is `SQLiteError.filesAreLost`. For a damaged one it is
  /// `SQLiteError.failed`, whose failure has `isOfDamagedFiles`, the code that was met first and the step `emptyWriteAheadLog`. It looks for both as
  /// its turn has come, at each try of its waits, which end by it, right before SQLite copies, and right before it cuts the log. So only this is
  /// left:
  /// - a file that is lost, or damage that is met, once SQLite has begun to copy: pages of the log are in the file then, and the log is not
  ///   cut. The words of the damage say so. Those of the lost file say only that the log was not emptied, as the steps go by what is at the
  ///   paths when a person looks, and by no copy into the file;
  /// - the same after the last look, in the microseconds of the cut itself;
  /// - a read that begins once the whole log is copied reads the file alone, and is not waited for: the damage that it meets can come after
  ///   the cut;
  /// - a loss that a look of another call has found in the same moment and not noted yet, where the file is back by the look made here;
  /// - damage that nothing has read, and damage that another program alone has met, is not known here.
  ///
  /// **Once a look has found a file lost, and while a look is not answered of each file, no write begins the log anew.** By itself one does, over
  /// the first pages of the log, once SQLite has copied the whole log into the file, and that file can be the one that is gone or emptied. As a
  /// `write` is refused by then, this is of the one whose loss was found after its own look, or in its commit. Once the log has as many
  /// pages as `PRAGMA wal_autocheckpoint` says, SQLite copies it into the file that it has open, at such a commit as at every other, which then
  /// lasts longer by that copy and its syncs. That a file is found again changes neither: it can have come back with what another program wrote, and that is why the log is kept. Only
  /// `forgetLossMetOnAPersonsWord(_:)` lets the log begin anew. Where a look was not answered and none has found a loss, it begins anew once the
  /// system answers again.
  ///
  /// **Into a file that was emptied SQLite copies nothing**, at a commit or in `vacuum()`, also where that file was moved, and nothing while
  /// the system does not say how long the file is. It would write the pages of its last writes alone, and zeros for all others, and
  /// `lostFiles()` would name the file no more. The length is asked right before each copy, so what is left is a file that is emptied in the
  /// moment between that look and SQLite's copy. Another program copies the log there still, where it uses SQLite by itself or has the version
  /// 0.29.0 or an earlier one of this package: a file that has bytes again by that is not named any more, and holds up nothing.
  ///
  /// **A call has met a damaged file** where SQLite came upon one in a read, a write, a `writeCopy(to:)` or any other call on this database,
  /// also where the body caught the error: that the file is malformed (11), is no database (26), or lacks a page of the log or of a copy
  /// (522). So it is where a transaction meets it as it begins and its caller was told already, of its cancel or of its limit: nobody is told
  /// of the damage then before another call meets it, or this one, `close()` or `vacuum()` refuses by it, as each of the two says itself.
  /// The database remembers it from before that call's read ends until the database is closed, and nothing takes it away. From then on
  /// SQLite copies the log into the file by itself no more, as it otherwise does after some commits, no write begins the log anew, and each
  /// `read` and each `write` is refused, as said at `write`.
  ///
  /// The code 267, of a full-text index that does not fit its table, does not count, though `isOfDamagedFiles` is true of it: the file may be
  /// whole, and a write mends the index. Where a page of the file is damaged under it, SQLite comes upon that by itself. A line of `PRAGMA
  /// integrity_check` that says the file is damaged is an answer and no error, and may not count either.
  ///
  /// Two others count, though the database's own file is whole, as SQLite does not say which file it found damaged: a temporary file, into
  /// which it writes what a large sort or `vacuum()` has no room for in memory, and the copy that `writeCopy(to:)` writes. The first needs a
  /// disk that gives back other bytes than were written, with no error, and the copy such a disk too, or something else that writes into its
  /// file while SQLite does. No row is lost by it, as the log and the file keep all that was committed, but reads and writes are refused by it as
  /// by any other until the database is opened anew: `closeGivingUpLostFiles()` closes it, and the next open reads both. Where something wrote
  /// into the copy's file before SQLite did, so that SQLite finds no database there as it opens it, it is known to be the copy, and does not
  /// count: `writeCopy(to:)` throws the code 21.
  public func emptyWriteAheadLog() async throws {
    try await writer.perform { [readers] connection in
      try connection.emptyWriteAheadLog(after: readers)
    }
  }

  /// The pages this database's writes put into the log since it was opened, those of the writes called before this
  /// included: what one write cost is the difference of two. It waits among the ordinary writes, so those of a `write` with the
  /// turn `.beforeOrdinaryWritesThatWait` that is called while it waits are included too.
  ///
  /// **An UPDATE that sets the value which is there already can write no page**, and counts none then, though `execute` returns its
  /// rows: SQLite compares the bytes of a row before it writes them over. Where an index has the column, the entry in the index is
  /// written all the same, and its page counts. So 0 says that nothing was put into the log, and not that no row was matched.
  ///
  /// It returns once every write called before it has ended, one that threw or was cancelled too, whose caller can be told
  /// before that: a write that is cancelled while it waits for another program's lock tells its caller at once, and has the
  /// connection until it has let go of that wait, as said at `write`. So a program that stops its work calls it last, to know that no write is
  /// under way.
  /// It waits for no read. Cancelled until its turn comes, it throws `CancellationError` at once, and says nothing of the writes.
  public func pagesWritten() async throws -> Int64 {
    try await writer.perform { connection in connection.pagesWritten }
  }

  /// In the transaction that `writing` began, up to its check and its commit.
  static func write<T>(
    on connection: Connection, _ body: (SQLiteWriteTx) throws -> T
  ) throws -> T {
    let tx = SQLiteWriteTx(connection)
    let value = try run(body, with: tx)
    guard connection.isInTransaction else { throw SQLiteError.rolledBack(sql: nil) }
    if let sql = tx.madeTemporary { throw SQLiteError.connectionSetting(sql: sql) }
    return value
  }

  /// `tx` ends before its transaction does, so a value that escaped its body never meets a later call's.
  private static func run<Tx: SQLiteReadTx, T>(_ body: (Tx) throws -> T, with tx: Tx) throws -> T {
    defer { tx.end() }
    return try body(tx)
  }

  @available(
    *, unavailable,
    message:
      "a body is synchronous: inside it read and write with the tx it was given (tx.rows, tx.row, tx.execute), and await before or after the call"
  )
  public func writeWithoutForeignKeys<T: Sendable>(
    _ body: @Sendable (SQLiteWriteTx) async throws -> T
  ) async throws -> T {
    fatalError("unavailable")
  }

  /// One snapshot, taken when `body` starts; reads run side by side. Cancellation, and a `@TaskLocal` in
  /// `body`, as `write`'s.
  ///
  /// Past `limit`, counted from the call, a body still waiting for a reader, or for another program's lock on the file,
  /// never runs, and one that started has its running statement stopped and its later ones refused:
  /// `SQLiteError.timedOut`. A body that asks SQLite for nothing more returns its value, however late.
  ///
  /// A read that ends so, or is cancelled, while it waits for another program's lock gives its reader to the next one within about a
  /// tenth of a second, but where SQLite makes its own tries for the log's index, which last some ten seconds: these go on to their end.
  ///
  /// **Once a file of the database was lost or a call has met damage, no read gives an answer**, by the rule that is said at `write`: refused
  /// from memory before `body` runs, and by the one look as it ends, in place of an error that `body` threw too. A file that was replaced or
  /// damaged can give older rows, or none where there are some, and a read can push rows out of the memory that is the last place to have them.
  /// The step is `beginRead` where `body` did not run, and `endRead` where it did. It is so after every loss, also where
  /// `SQLiteLossMet.aCopyCanLackRows` is false.
  public func read<T: Sendable>(
    within limit: Duration? = nil, _ body: @Sendable (SQLiteReadTx) throws -> T
  ) async throws -> T {
    let limit = limit.map(ReadLimit.init)
    return try await readers.perform(
      within: limit, in: limit.map(Self.reading) ?? Self.reading, unless: refusalOfARead
    ) { connection in
      let tx = SQLiteReadTx(connection, readOnly: true)
      guard let limit else { return try Self.run(body, with: tx) }
      return try connection.limited(to: limit) { try Self.run(body, with: tx) }
    }
  }

  private static let reading = Lane.Frame(
    begin: {
      try $0.control("BEGIN DEFERRED", during: .beginRead)
      // a deferred BEGIN takes no snapshot until the first read: read now, so the snapshot is the body's start
      _ = try $0.pragma("PRAGMA schema_version", during: .beginRead)
    },
    commit: committing, undo: { $0.rollbackIfOpen() }, end: { _ in })

  /// A limit that passed as the transaction began refuses the call there, before its body: no body ran, so nothing looks for lost files.
  private static func reading(within limit: ReadLimit) -> Lane.Frame {
    Lane.Frame(
      begin: {
        try reading.begin($0)
        if limit.hasPassed { throw limit.neverStartedError }
      }, commit: reading.commit, undo: reading.undo, end: reading.end)
  }

  @available(
    *, unavailable,
    message:
      "a body is synchronous: inside it read and write with the tx it was given (tx.rows, tx.row, tx.execute), and await before or after the call"
  )
  public func read<T: Sendable>(
    within limit: Duration? = nil, _ body: @Sendable (SQLiteReadTx) async throws -> T
  ) async throws -> T {
    fatalError("unavailable")
  }

  /// **For README's steps by which rows are saved out of a program whose database lost a file or met a damaged one, and for nothing
  /// else**: "Watch the files of an open database" and "Have a running program give its rows". One of the readers runs `body`, and what
  /// it gives can be the last that has a row: a page that this connection has in its memory, or a file that is at no path any more. It
  /// can as well be a row that is older than the last commit, or of another database's file, and a row that is missing here is no sign
  /// that there is none. So a program that serves its answers from this gives what must not be given after a loss: a person compares
  /// what comes out, by those steps.
  ///
  /// It refuses nothing by `lossMet` or `damageMet`, asks the system nothing of the files, and runs also where neither has anything, as a
  /// person or a check can know of a loss before the database does. The value of `body` is returned also where `body` caught the error of a
  /// damaged file, and an error that leaves `body` is thrown as it is. The transaction ends by a rollback, which takes no page out of the
  /// memory of the connection.
  ///
  /// The wait for a reader and for another program's lock, cancellation, and a `@TaskLocal` in `body` are as `read`'s without a limit.
  public func readToRescueRows<T: Sendable>(
    _ body: @Sendable (SQLiteReadTx) throws -> T
  ) async throws -> T {
    try await readers.perform(in: Self.readingToRescueRows) { connection in
      try Self.run(body, with: SQLiteReadTx(connection, readOnly: true))
    }
  }

  private static let readingToRescueRows = Lane.Frame(
    begin: reading.begin, commit: reading.undo, undo: reading.undo, end: { _ in })

  @available(
    *, unavailable,
    message:
      "a body is synchronous: inside it read and write with the tx it was given (tx.rows, tx.row, tx.execute), and await before or after the call"
  )
  public func readToRescueRows<T: Sendable>(
    _ body: @Sendable (SQLiteReadTx) async throws -> T
  ) async throws -> T {
    fatalError("unavailable")
  }

  /// As `readToRescueRows(_:)`, for README's steps alone, by the connection that writes, whose memory can have a row that no reader has.
  ///
  /// **It keeps nothing that `body` writes**: the transaction is rolled back whatever `body` does, and the value of `body` is returned. `body`
  /// is given a transaction that can write for the one statement of those steps that has to, `PRAGMA user_version = 0`, after which SQLite
  /// reads a long value from the memory of the connection. After a change the rollback takes the pages that were changed out of that
  /// memory, so the steps say what is read before it; where nothing was changed it takes none.
  ///
  /// It takes its turn among the ordinary writes, and holds the write lock while `body` runs. All else is as for `write`.
  public func readToRescueRowsByTheWriter<T: Sendable>(
    _ body: @Sendable (SQLiteWriteTx) throws -> T
  ) async throws -> T {
    try await writer.perform(in: Self.readingToRescueRowsByTheWriter) { connection in
      try Self.run(body, with: SQLiteWriteTx(connection))
    }
  }

  private static let readingToRescueRowsByTheWriter = Lane.Frame(
    begin: writing.begin, commit: writing.undo, undo: writing.undo, end: { _ in })

  @available(
    *, unavailable,
    message:
      "a body is synchronous: inside it read and write with the tx it was given (tx.rows, tx.row, tx.execute), and await before or after the call"
  )
  public func readToRescueRowsByTheWriter<T: Sendable>(
    _ body: @Sendable (SQLiteWriteTx) async throws -> T
  ) async throws -> T {
    fatalError("unavailable")
  }
}

extension SQLiteDatabase {
  /// OneSQLiteTesting's `executeWithoutSecureDelete`, which needs a connection this package gives to nobody: on one of its
  /// own, opened for the one statement.
  package static func execute(_ sql: SQL, withoutSecureDeleteOnDatabaseAt path: String)
    throws(SQLiteError) -> Int
  {
    let watch = WatchOfThisThread.takeOff()
    defer { watch.putBack() }
    let connection = try Connection(
      writing: path, file: .mustExist, busyTimeout: SQLiteDatabase.busyTimeoutLeftOut)
    defer { connection.close() }
    try connection.control("PRAGMA secure_delete = OFF", during: .open)
    switch try connection.execute(sql.text, binding: sql.binds, pieces: sql.pieces) {
    case .changed(let rows): return rows
    case .madeTemporary: throw .connectionSetting(sql: sql.text)
    }
  }
}

extension SQLiteDatabase {
  /// What `work` gives on each connection of `lane`, once each was free for it: after the calls made before. `work` gives nil on a
  /// connection where it was done before. Nil where the lane was closed before all had it; a close that only waits stops nothing here,
  /// as it may leave the database open.
  func onEachConnection<T: Sendable>(
    of lane: Lane, _ work: @escaping @Sendable (Connection) -> T?
  ) async -> [T]? {
    var given: [T] = []
    while given.count < lane.threadCount {
      let turn = await withTaskGroup(of: T??.self) { group in
        for _ in 0..<lane.threadCount {
          group.addTask {
            await lane.afterTheCalls { connection in
              if let given = work(connection) { return given }
              // holds the thread, so that one that has another connection takes the next call
              pause(.milliseconds(1))
              return nil
            }
          }
        }
        return await group.reduce(into: [T??]()) { $0.append($1) }
      }
      for one in turn {
        guard let one else { return nil }
        if let one { given.append(one) }
      }
    }
    return given
  }

  // Each of the two pairs below begins on the writer as a call does, which a close under way refuses, and goes on with the readers
  // whether or not one has begun since. So no close comes between the two and leaves the database open with the writer alone begun

  /// OneSQLiteTesting's `refusingTheLookForLostFiles(on:_:)`, called by nothing else, with one `endRefusingTheLookForLostFiles()` after
  /// each that returned true. False, and nothing is begun, where another has begun and not ended. In a task of its own, as the next.
  package func beginRefusingTheLookForLostFiles() async throws -> Bool {
    try await Task {
      let isFirst = try await writer.perform { connection in
        defer { connection.isTheLookForLostFilesRefused = true }
        return !connection.isTheLookForLostFilesRefused
      }
      guard isFirst else { return false }
      _ = await onEachConnection(of: readers) { Self.refusingTheLook(true, on: $0) }
      return true
    }.value
  }

  /// Does nothing on a connection that is closed.
  package func endRefusingTheLookForLostFiles() async {
    await Task {
      _ = await onEachConnection(of: readers) { Self.refusingTheLook(false, on: $0) }
      _ = await onEachConnection(of: writer) { Self.refusingTheLook(false, on: $0) }
    }.value
  }

  /// Nil where it was so already.
  private static func refusingTheLook(_ isRefused: Bool, on connection: Connection) -> Void? {
    guard connection.isTheLookForLostFilesRefused != isRefused else { return nil }
    connection.isTheLookForLostFilesRefused = isRefused
    return ()
  }

  /// OneSQLiteTesting's `statementsThatRan(on:_:)`, called by nothing else, with one `endNotingStatements()` after each that
  /// returned true. False, and nothing is begun, where another has begun and not ended.
  ///
  /// In a task of its own, as the other too: a cancelled one would leave some connections noting, for good.
  package func beginNotingStatements() async throws -> Bool {
    try await Task {
      // the writer first here, and last at the end: who gets it finds no reader that notes for another
      guard try await writer.perform({ $0.beginNotingStatements() }) else { return false }
      _ = await onEachConnection(of: readers) { $0.beginNotingStatements() ? () : nil }
      return true
    }.value
  }

  /// The statements of every call made before this one, but of those that ended before `beginNotingStatements()`. Throws
  /// `SQLiteError.closed` where the database was closed.
  package func endNotingStatements() async throws -> NotedStatements {
    let (ofReaders, ofWriter) = await Task {
      let ofReaders = await onEachConnection(of: readers, Self.statementsNoted)
      return (ofReaders, await onEachConnection(of: writer, Self.statementsNoted))
    }.value
    guard let ofReaders, let ofWriter else { throw SQLiteError.closed }
    var places: [ExactText: Int] = [:]
    var statements: [NotedStatement] = []
    for statement in (ofReaders + ofWriter).joined().sorted(by: { $0.began < $1.began }) {
      if let place = places[ExactText(statement.sql)] {
        statements[place].runs += statement.runs
        statements[place].steps += statement.steps
      } else {
        places[ExactText(statement.sql)] = statements.count
        statements.append(statement)
      }
    }
    let limit = StatementNotes.limit
    guard statements.count <= limit else {
      return .tooMany(limit: limit, onePastIt: statements[limit].sql)
    }
    return .all(statements)
  }

  /// Each plan by the connection that ran the statement: two can have read other statistics, of which SQLite tells none that
  /// they changed.
  @Sendable private static func statementsNoted(on connection: Connection) -> [NotedStatement]? {
    guard let notes = connection.endNotingStatements() else { return nil }
    defer { reading.undo(connection) }
    let began = Result { () throws(SQLiteError) in
      try connection.control("BEGIN DEFERRED", during: .beginRead)
    }
    return notes.inOrder.map { run in
      NotedStatement(
        sql: run.sql,
        plan: began.flatMap { _ in
          Result { () throws(SQLiteError) in try connection.plan(of: run.statement) }
        }, runs: run.count, steps: run.steps, began: run.began)
    }
  }
}

public class SQLiteReadTx: ~Sendable {
  private var connection: Connection?
  private let isReadOnly: Bool

  fileprivate init(_ connection: Connection, readOnly: Bool) {
    self.connection = connection
    isReadOnly = readOnly
  }

  fileprivate func end() { connection = nil }

  fileprivate func connection(for sql: String) throws(SQLiteError) -> Connection {
    guard let connection else { throw .transactionEnded }
    try connection.refuseAfterTheLimitOrARollback(sql)
    return connection
  }

  /// Every row at once, in memory: where nothing bounds their count, `forEachRow` keeps none.
  public func rows(_ sql: SQL) throws(SQLiteError) -> [SQLiteRow] {
    try rows(sql, atMostOne: false, oneColumn: false)
  }

  /// Gives `body` each row in turn and keeps none, so that memory does not grow with their count. The rows of a RETURNING too:
  /// SQLite has then made every change before the first row comes, and keeps the rows in a temporary file where they are many.
  ///
  /// What `body` throws leaves the call, and no further row is read; the transaction goes on where that error is caught.
  /// `body` may call the transaction: another statement, the same one again, and a `forEachRow` inside.
  ///
  /// It may write to any table but one that this statement reads (`SQLiteError.writeOfWhatIsRead`), itself or by a trigger or
  /// a foreign key's action, as SQLite does not say whether a row so written comes. Refused so are also:
  /// - an ALTER TABLE of a table that is read;
  /// - a write through a view that this statement reads, whatever table its trigger writes to;
  /// - a write to a table whose name this statement gives to a CTE that is `MATERIALIZED` and of which it uses no column, as in
  ///   `SELECT count(*)`, though it reads the CTE alone: give the CTE another name;
  /// - every write where this statement is a PRAGMA, as `PRAGMA foreign_key_check` is: SQLite does not say which tables it reads.
  ///   Take its rows with `rows`, and write then.
  ///
  /// A statement that writes and returns rows has read all that it reads by its first row, so `body` may then write to every
  /// table, also to the one that it changed. But until this call has returned SQLite itself refuses the DROP of any table,
  /// index or column as locked, whichever statement gives the rows.
  ///
  /// Not known, and so not refused, is what a statement reads or changes with no word of SQLite's. Rows so inserted may come,
  /// without an end where each brings one more:
  /// - what a virtual table reads of its own: a write to the `content=` table of an FTS5 index that is read, to a table that
  ///   the index keeps for itself, or to one that `pragma_foreign_key_check` and its like read in a SELECT;
  /// - `sqlite_sequence`, which an INSERT into a table with AUTOINCREMENT changes.
  ///
  /// Where the limit of `read(within:)` passes between two rows, no further one comes: `SQLiteError.timedOut`.
  public func forEachRow(_ sql: SQL, _ body: (SQLiteRow) throws -> Void) throws {
    try connection(for: sql.text).forEachRow(
      sql.text, binding: sql.binds, pieces: sql.pieces, readOnly: isReadOnly, body)
  }

  public func row(_ sql: SQL) throws(SQLiteError) -> SQLiteRow? {
    try rows(sql, atMostOne: true, oneColumn: false).first
  }

  /// Nil for no row and for NULL: where the two differ, `row` is nil for no row alone, and `oneValue` reads what is always
  /// there, as a count is, into no Optional.
  public func value(_ sql: SQL) throws(SQLiteError) -> Int64? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> Int? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> Double? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> Bool? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> String? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> Data? { try one(sql) }
  public func value(_ sql: SQL) throws(SQLiteError) -> Date? { try one(sql) }

  /// The value of a statement that always gives one row, as `SELECT count(*)`, `PRAGMA user_version` and the RETURNING of an INSERT of one
  /// row do: no row is `SQLiteError.noRow`, and a NULL is `SQLiteError.noValue`. Where either may come, `value` gives nil for it: `max()`,
  /// `min()`, `avg()` and `sum()` give their one row over no rows too, with a NULL. A second row and a second column are refused as `value`
  /// refuses them.
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Int64 { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Int { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Double { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Bool { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> String { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Data { try certain(sql) }
  public func oneValue(_ sql: SQL) throws(SQLiteError) -> Date { try certain(sql) }

  public func values(_ sql: SQL) throws(SQLiteError) -> [Int64] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Int] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Double] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Bool] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [String] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Data] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Date] { try column(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Int64?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Int?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Double?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Bool?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [String?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Data?] { try optionalColumn(sql) }
  public func values(_ sql: SQL) throws(SQLiteError) -> [Date?] { try optionalColumn(sql) }

  @available(
    *, unavailable,
    message:
      "a value is read as Int64, Int, Double, Bool, String, Data or Date: read it into an Optional of one of them and convert (an enum's or an id's init(rawValue:)); a column of unknown type is read through tx.row as SQLiteValue"
  )
  public func value<T>(_ sql: SQL) throws(SQLiteError) -> T { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "a value is read as Int64, Int, Double, Bool, String, Data or Date: read it into one of them and convert (an enum's or an id's init(rawValue:)); a column of unknown type is read through tx.row as SQLiteValue"
  )
  public func oneValue<T>(_ sql: SQL) throws(SQLiteError) -> T { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "values are read as an array of Int64, Int, Double, Bool, String, Data or Date, or of an Optional of one: read them into one of those and convert (an enum's or an id's init(rawValue:))"
  )
  public func values<T>(_ sql: SQL) throws(SQLiteError) -> T { fatalError("unavailable") }

  /// What `db.lostFiles()` says, asked of the connection that the body has, so that it waits for no reader and for nothing
  /// else. The documentation of `db.lostFiles()` has what it tells and what it does not.
  ///
  /// **Each `write` and each `read` asks this by itself as its body ends**, and throws where a file is lost: no body has to do it for that. It is
  /// for a body that is about to do something that no rollback takes back, as to write a file or to send a message, and asks this right before,
  /// and then `db.lossMet` and `db.damageMet` too: a loss that another call found, whose file is back by now, is not in this answer, and the call
  /// throws by it all the same.
  /// It says what is so as it is asked, so a loss after it is not told. What the body itself has read or written before makes no difference to
  /// the answer.
  ///
  /// The database remembers what it finds, whatever becomes of the body and of its caller: see `db.lossMet`.
  public func lostFiles() throws(SQLiteError) -> [SQLiteLostFile] {
    guard let connection else { throw .transactionEnded }
    return try connection.lostFiles()
  }

  fileprivate func rows(_ sql: SQL, named: String? = nil, atMostOne: Bool, oneColumn: Bool)
    throws(SQLiteError) -> [SQLiteRow]
  {
    try connection(for: sql.text).rows(
      sql.text, binding: sql.binds, pieces: sql.pieces, named: named ?? sql.text,
      readOnly: isReadOnly,
      atMostOne: atMostOne, oneColumn: oneColumn)
  }

  private func one<T: SQLiteConvertible>(_ sql: SQL) throws(SQLiteError) -> T? {
    try rows(sql, atMostOne: true, oneColumn: true).first?.onlyOptionalValue()
  }

  private func certain<T: SQLiteConvertible>(_ sql: SQL) throws(SQLiteError) -> T {
    guard let row = try rows(sql, atMostOne: true, oneColumn: true).first else {
      throw .noRow(sql: sql.text)
    }
    guard row.values[0] != .null else {
      throw .noValue(column: row.columns.names[0], sql: sql.text, wanted: T.sqliteTypeName)
    }
    return try row.onlyValue()
  }

  private func column<T: SQLiteConvertible>(_ sql: SQL) throws(SQLiteError) -> [T] {
    try rows(sql, atMostOne: false, oneColumn: true).map { row throws(SQLiteError) in
      try row.onlyValue()
    }
  }

  private func optionalColumn<T: SQLiteConvertible>(_ sql: SQL) throws(SQLiteError) -> [T?] {
    try rows(sql, atMostOne: false, oneColumn: true).map { row throws(SQLiteError) in
      try row.onlyOptionalValue()
    }
  }

  /// Runs nothing, and makes every refusal a call makes before running but those its values alone show (a NaN, a
  /// Date outside its years) and those of the call (`execute` for rows, a write in a read). The names of the result's
  /// columns, which it returns, tell the call: none for `execute`, one for `value`, `oneValue` and `values`.
  @discardableResult
  public func prepare(_ sql: SQL) throws(SQLiteError) -> [String] {
    try connection(for: sql.text).check(sql.text, pieces: sql.pieces)
  }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func rows(_ sql: String) throws(SQLiteError) -> [SQLiteRow] { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func forEachRow(_ sql: String, _ body: (SQLiteRow) throws -> Void) throws {
    fatalError("unavailable")
  }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func row(_ sql: String) throws(SQLiteError) -> SQLiteRow? { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  @_disfavoredOverload
  public func value<T>(_ sql: String) throws(SQLiteError) -> T { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  @_disfavoredOverload
  public func oneValue<T>(_ sql: String) throws(SQLiteError) -> T { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  @_disfavoredOverload
  public func values<T>(_ sql: String) throws(SQLiteError) -> T { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func prepare(_ sql: String) throws(SQLiteError) -> [String] { fatalError("unavailable") }
}

public final class SQLiteWriteTx: SQLiteReadTx, ~Sendable {
  /// The commit refuses it too: a body that caught `execute`'s refusal keeps nothing outside the file.
  fileprivate var madeTemporary: String?

  fileprivate init(_ connection: Connection) {
    super.init(connection, readOnly: false)
  }

  /// The rows it changed itself: a trigger's and a cascade's not counted. 0 for what is no INSERT, UPDATE or DELETE (a change
  /// of the schema, a REINDEX, an ANALYZE), whatever rows SQLite writes and counts meanwhile.
  @discardableResult
  public func execute(_ sql: SQL) throws(SQLiteError) -> Int {
    let executed = try connection(for: sql.text).execute(
      sql.text, binding: sql.binds, pieces: sql.pieces)
    switch executed {
    case .changed(let rows): return rows
    case .madeTemporary:
      if madeTemporary == nil { madeTemporary = sql.text }
      throw .connectionSetting(sql: sql.text)
    }
  }

  /// The id of the one row inserted, read with an added RETURNING of the rowid: the statement's own, never a trigger's. Where an
  /// `ON CONFLICT … DO UPDATE` updated a row in place of the insert, it is the id of the row updated, and nothing tells the two
  /// apart. One whose own WHERE left the row as it was gives none: `SQLiteError.nothingInserted`.
  @discardableResult
  public func insert(_ sql: SQL) throws(SQLiteError) -> Int64 {
    let pieces = try connection(for: sql.text).insertion(of: sql.text, pieces: sql.pieces)
    let returning = SQL(pieces: pieces, binds: sql.binds)
    // of one column by the RETURNING that the package wrote
    let inserted = try rows(returning, named: sql.text, atMostOne: true, oneColumn: false)
    guard let row = inserted.first else { throw .nothingInserted(sql: sql.text) }
    return try row.onlyValue()
  }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func execute(_ sql: String) throws(SQLiteError) -> Int { fatalError("unavailable") }

  @available(
    *, unavailable,
    message:
      "SQL is a string literal at the call, each value written in it as \\(value): a statement kept in a constant is declared `let q: SQL = \"…\"`, and a part shared by several is joined with \\(sql:)"
  )
  public func insert(_ sql: String) throws(SQLiteError) -> Int64 { fatalError("unavailable") }
}
