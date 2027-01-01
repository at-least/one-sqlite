import Foundation
import OneSQLite
import OneSQLiteTesting
import Synchronization
import TestSupport
import Testing

/// The first line by which a check of the program's own said that the file is damaged, and nothing else: `db.damageMet` does not
/// know it, as a line is an answer and no failure. What a call met of damage is in `db.damageMet`, and each loss in
/// `db.lossMet`. Made as the database is opened, and given to `saveIfAFileIsLost` and to `end`.
actor DamageThatACheckFound {
  private(set) var line: String?
  func note(_ line: String) { if self.line == nil { self.line = line } }
}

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

/// Runs each piece of a task as it comes, but the first one that comes once `db` has forgotten its losses: that one is held until `release()`. So
/// what the task awaited has been done, and the task does not know it yet.
///
/// The forgetting has to come once the task waits for it: where it is through before that, the task goes on without a new piece, and the first
/// one that is held is the actor's own, which nobody else can call then. So the test holds up the forgetting until `taskWaits`.
final class HoldsTheAnswerOfAForgetting: TaskExecutor {
  private struct Pieces {
    var held: UnownedJob?
    var hasHeld = false
    var haveCome = false
    /// Those that have come and are not through.
    var underWay = 0
  }
  private let db: SQLiteDatabase
  private let pieces = Mutex(Pieces())
  private let queue = DispatchQueue(label: "HoldsTheAnswerOfAForgetting")

  init(of db: SQLiteDatabase) { self.db = db }

  var hasHeld: Bool { pieces.withLock(\.hasHeld) }
  /// Whether the task has begun and waits for something that is not its own, or has ended.
  var taskWaits: Bool { pieces.withLock { $0.haveCome && $0.underWay == 0 } }

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    let isKept = pieces.withLock {
      ($0.haveCome, $0.underWay) = (true, $0.underWay + 1)
      guard !$0.hasHeld, db.lossMet == nil else { return false }
      ($0.held, $0.hasHeld) = (job, true)
      return true
    }
    if !isKept { run(job) }
  }

  func release() {
    let job = pieces.withLock {
      defer { $0.held = nil }
      return $0.held
    }
    if let job { run(job) }
  }

  private func run(_ job: UnownedJob) {
    queue.async {
      unsafe job.runSynchronously(on: self.asUnownedTaskExecutor())
      self.pieces.withLock { $0.underWay -= 1 }
    }
  }
}

private struct FilesAreLostOrDamaged: Error {}

/// README's "Watch the files of an open database": its program, and then its person's steps where the copy has everything.
@Suite struct WatchFilesTests {
  actor Seen {
    private(set) var did: [String] = []
    func add(_ deed: String) { did.append(deed) }
  }

  struct Program {
    let seen = Seen()
    /// Where given, each message is a line of this file too, for a test of a program that ends.
    var told: URL?
    /// Where given, each message is written there too, and a write that fails is passed over, as README says.
    var log: FileHandle?

    /// What was under way as the program was told to stop its work, which this waits for.
    var underWay: @Sendable () async -> Void = {}

    func stopWork() async {
      await underWay()
      await seen.add("stopped the work")
    }
    func tellAPerson(_ message: String) async {
      await seen.add("told: \(message)")
      try? log?.write(contentsOf: Data("\(message)\n".utf8))
      guard let told else { return }
      let before = (try? Data(contentsOf: told)) ?? Data()
      do { try (before + Data("\(message)\n".utf8)).write(to: told) } catch {
        Issue.record(
          "the write of \(told.path) with the message \(message) added failed with \(error), want it in that file, which the test reads"
        )
      }
    }

    /// Called in a body right before it does something that no rollback takes back. It throws where a file of the database is lost, was
    /// lost before, though it is back by now, or was found damaged: nothing that the body wrote is kept then.
    func throwIfAFileIsLostOrDamaged(of db: SQLiteDatabase, askedBy tx: SQLiteReadTx) throws {
      // the look first, as `db.lossMet` has by then what it finds, beside what any other call found
      _ = try tx.lostFiles()
      if db.lossMet != nil || db.damageMet != nil { throw FilesAreLostOrDamaged() }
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
  }

  private static let notAll =
    "-- not all readers were asked at once: end the other reads, and ask ten times in all, one call after the other"

  /// As README has the person do it: the program is asked again for as long as its answer has the line that not all readers were
  /// asked. It has that line too where one of the four reads got no turn within the program's second, or had failed a hundred times
  /// before the others began.
  private func answerOfAllReaders(
    of db: SQLiteDatabase, to statement: String, file: String = #fileID, line: Int = #line
  ) async throws -> [String] {
    var answer: [String] = []
    try await until(
      { !answer.contains { $0.hasPrefix("-- not all readers ") } },
      after: { answer = await Program().askEachReader(of: db, statement) },
      awaiting:
        "an answer of askEachReader without a line \"-- not all readers\", where no other read is under way and one reader at most cannot begin",
      file: file, line: line)
    return answer
  }

  private enum Fate: String, CaseIterable, CustomTestStringConvertible {
    case fileDeleted = "the file was deleted"
    case allDeleted = "the file, the log and the -shm file were deleted"
    case renamed = "the file was renamed"
    var testDescription: String { rawValue }

    func befall(_ path: String) throws {
      let files = FileManager.default
      switch self {
      case .fileDeleted: try files.removeItem(atPath: path)
      case .allDeleted:
        for end in ["", "-wal", "-shm"] { try files.removeItem(atPath: path + end) }
      case .renamed: try files.moveItem(atPath: path, toPath: path + ".renamed")
      }
    }
  }

  @Test(arguments: Fate.allCases)
  private func theCopyThatTheWatchingProgramWritesTakesThePlaceOfTheLostFiles(_ fate: Fate)
    async throws
  {
    try await withScratch { folder in
      let (path, saved) = (folder.appending(path: "test.db").path, folder.appending(path: "saved"))
      let moved = folder.appending(path: "moved")
      for new in [saved, moved] {
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
      }
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
      let (program, check) = (Program(), DamageThatACheckFound())
      #expect(
        try await !program.saveIfAFileIsLost(
          from: db, remembering: check, into: saved.path))
      #expect(await program.seen.did == [])
      try fate.befall(path)
      #expect(try await refusal { try await insertIntoT(2, in: db) } == .byALoss(.commit))

      #expect(
        try await program.saveIfAFileIsLost(
          from: db, remembering: check, into: saved.path))
      let copies = try FileManager.default.contentsOfDirectory(atPath: saved.path)
      let copy = saved.appending(path: try #require(copies.first)).path
      #expect(copies.count == 1)
      let did = await program.seen.did
      try #require(did.count == 2)
      #expect(did[0] == "stopped the work")
      #expect(did[1].contains("A copy is at \(copy)."))

      await db.closeGivingUpLostFiles()
      for end in ["", "-wal", "-journal"] where FileManager.default.fileExists(atPath: path + end) {
        try FileManager.default.moveItem(
          atPath: path + end, toPath: moved.appending(path: "test.db" + end).path)
      }
      try FileManager.default.copyItem(atPath: copy, toPath: path)
      #expect(try await rows(ofDatabaseAt: path) == [1])
    }
  }

  /// Each reader is given a quarter of the rows by a read that ends only once all four have begun, and then an older copy is
  /// written over the file, as by `cp`.
  @Test func aRowThatOneReaderAloneHasInItsMemoryIsGivenWhereEachReaderIsAsked() async throws {
    try await withScratch { folder in
      let (path, backup) = (folder.appending(path: "test.db").path, folder.appending(path: "old"))
      let db = try await freshDatabase(folder)
      try await db.writeCopy(to: backup.path)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL)")
        for _ in 1...1000 {
          try tx.execute(
            "INSERT INTO \"long\" (\"note\") VALUES (\(String(repeating: "n", count: 400)))")
        }
      }
      try await db.emptyWriteAheadLog()
      let begun = DispatchGroup()
      for _ in 0..<db.readerCount { begun.enter() }
      try await withThrowingTaskGroup(of: Void.self) { group in
        for quarter in 0..<4 {
          group.addTask {
            let count = try await db.read { tx in
              begun.leave()
              try #require(begun.wait(timeout: .now() + patience) == .success)
              return try tx.rows(
                "SELECT \"note\" FROM \"long\" WHERE \"id\" > \(quarter * 250) AND \"id\" <= \(quarter * 250 + 250)"
              ).count
            }
            #expect(count == 250)
          }
        }
        try await group.waitForAll()
      }
      let file = try FileHandle(forWritingTo: URL(filePath: path))
      try file.truncate(atOffset: 0)
      try file.write(contentsOf: Data(contentsOf: backup))
      try file.close()

      for id in [125, 375, 625, 875] {
        let given = try await answerOfAllReaders(
          of: db,
          to: "SELECT \"id\" || ' ' || length(\"note\")\nFROM \"long\" WHERE \"id\" = \(id)")
        #expect(given.contains("\(id) 400"))
        let failed = given.filter { $0 != "\(id) 400" }
        #expect(
          !failed.isEmpty, "the readers without the row read a file that lacks it, and say so")
        #expect(
          failed.allSatisfy { $0.hasPrefix("-- a reader failed: ") && !$0.contains("\n") },
          "sqlite3 takes one line for a comment, and the rest of a longer answer for a statement that the next rows are part of"
        )
      }
    }
  }

  /// What a person can have the program do before the readers are asked for a row that no other place has.
  enum AskedBefore: CaseIterable { case nothing, aCopy, manyOtherRows }

  /// So README has the keys that gave no row asked for before all others, and a copy after them. Three readers are held, so that
  /// the fourth has the row in its memory, and is the one that does what is asked for.
  @Test(arguments: AskedBefore.allCases)
  func aCopyOrManyOtherRowsAskedForFirstTakeTheRowThatOneReaderAloneHas(_ before: AskedBefore)
    async throws
  {
    try await withScratch { folder in
      let (path, backup) = (folder.appending(path: "test.db").path, folder.appending(path: "old"))
      let db = try await freshDatabase(folder)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL)")
        for _ in 1...1000 {
          try tx.execute(
            "INSERT INTO \"long\" (\"note\") VALUES (\(String(repeating: "n", count: 3500)))")
        }
      }
      try await db.writeCopy(to: backup.path)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      try await db.emptyWriteAheadLog()

      try await withReadersHeld(db.readerCount - 1, of: db) {
        let row: SQL = "SELECT CAST(\"x\" AS TEXT) FROM \"t\""
        #expect(try await db.read { tx in try tx.values(row) as [String] } == ["7"])
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: Data(contentsOf: backup))
        try file.close()
        switch before {
        case .nothing: break
        case .aCopy: try await db.writeCopy(to: folder.appending(path: "copy").path)
        case .manyOtherRows:
          let count = try await db.read { tx in try tx.rows("SELECT \"note\" FROM \"long\"").count }
          #expect(count == 1000)
        }
        let given = try await db.read { tx in try tx.values(row) as [String] }
        #expect(given == (before == .nothing ? ["7"] : []))
      }
    }
  }

  /// What a program asks after `stopWork()` where a file was lost since the last look: the log here, after which another program changed the
  /// file. One reader alone has the row 7. README has the look come first, as the check reads the whole file.
  @Test(arguments: [true, false])
  func theLookBeforeTheTwoQuestionsTellsOfALossAndCostsNoRowAndTheCheckCostsOne(looksFirst: Bool)
    async throws
  {
    try await withScratch { folder in
      let (path, backup) = (folder.appending(path: "test.db").path, folder.appending(path: "old"))
      let db = try await freshDatabase(folder)
      try await db.write { tx in
        try tx.execute("CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL)")
        for _ in 1...1000 {
          try tx.execute(
            "INSERT INTO \"long\" (\"note\") VALUES (\(String(repeating: "n", count: 3500)))")
        }
      }
      try await db.writeCopy(to: backup.path)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      try await db.emptyWriteAheadLog()

      try await withReadersHeld(db.readerCount - 1, of: db) {
        let row: SQL = "SELECT \"x\" FROM \"t\""
        #expect(try await db.readToRescueRows { tx in try tx.values(row) as [Int] } == [7])
        try FileManager.default.removeItem(atPath: path + "-wal")
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        try file.write(contentsOf: Data(contentsOf: backup))
        try file.close()

        if looksFirst {
          #expect(try await db.lostFiles().map(\.path) == [path + "-wal"])
          #expect(db.lossMet != nil)
        } else {
          _ = try await db.readToRescueRows { tx in
            try tx.values("SELECT \"quick_check\" FROM pragma_quick_check") as [String]
          }
        }
        #expect(
          try await db.readToRescueRows { tx in try tx.values(row) as [Int] }
            == (looksFirst ? [7] : []))
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func anAnswerSaysThatNotAllReadersWereAskedWhereAnotherReadHoldsOne() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
      let statement = "SELECT CAST(\"x\" AS TEXT) FROM \"t\""
      try await withReadersHeld(1, of: db) {
        #expect(await Program().askEachReader(of: db, statement) == [Self.notAll, "1"])
      }
      #expect(try await answerOfAllReaders(of: db, to: statement) == ["1"])
    }
  }

  private static let row = "SELECT CAST(\"x\" AS TEXT) FROM \"t\""

  /// A database with the row 7 in its log alone, of whose readers `having` have it in their memory. The others read last before it
  /// was written, and lack the page that a read begins with too: the log is cut to no bytes.
  private func databaseWithItsLogCut(_ folder: URL, readersHavingTheRow having: Int) async throws
    -> SQLiteDatabase
  {
    let db = try await freshDatabase(folder)
    try await withReadersHeld(db.readerCount - having, of: db) {
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      // at once, so that each is another reader's
      try await withReadersHeld(
        having, of: db,
        eachAfter: { tx in
          let read = try tx.values(SQL(trusted: Self.row)) as [String]
          try #require(read == ["7"])
        }
      ) {}
      let log = folder.appending(path: "test.db-wal").path
      try #require(unsafe truncate(log, 0) == 0)
    }
    return db
  }

  /// The reader with the row is held first, so that all calls meet the other three, each of which is free again at once.
  @Test func anAnswerWithoutTheRowOfOneReaderSaysSoWhereTheOtherThreeCannotBegin() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await databaseWithItsLogCut(folder, readersHavingTheRow: 1)
        let latch = holds.latch()
        let holding = holds.task {
          // each other reader throws before it holds anything
          while true {
            do {
              return try await db.readToRescueRows { _ in try latch.hold() }
            } catch let error as SQLiteError {
              guard case .failed = error else { throw error }
            }
          }
        }
        try await latch.waitEntered()
        let without = await Program().askEachReader(of: db, Self.row)
        #expect(!without.contains("7"))
        #expect(without.contains { $0.hasPrefix("-- a reader failed: SQLite failed (522): ") })
        #expect(
          without.contains { $0.hasPrefix(Self.notKnown(0)) },
          "the answer that lacks the row: \(without)")
        latch.release()
        try await holding.value

        // asked again while it says `notAll`: under load the program's second can end before the other three have given up, and a
        // second read then begins on the reader that the first lets go
        var answer: [String] = []
        try await until(
          { answer.contains("7") && !answer.contains(Self.notAll) },
          after: { answer = await Program().askEachReader(of: db, Self.row) },
          awaiting:
            "an answer of askEachReader with the row that one reader has and without the line that not all readers were asked at once"
        )
        #expect(answer.contains { $0.hasPrefix(Self.notKnown(1)) }, "\(answer)")
      }
    }
  }

  /// Its call fails before its read began, as that of a reader that cannot begin does, and says nothing of the reader, which has the
  /// row. The three others wait a second for it: where that is over before the cancellation comes, the answer has its line by that.
  @Test func anAnswerSaysThatAReaderMayNotHaveBeenAskedWhereTheCallThatWaitedForItWasCancelled()
    async throws
  {
    try await withScratch { folder in
      let (path, backup) = (folder.appending(path: "test.db").path, folder.appending(path: "old"))
      let db = try await freshDatabase(folder)
      try await db.writeCopy(to: backup.path)
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      try await db.emptyWriteAheadLog()
      let answer = try await withReadersHeld(
        1, of: db,
        eachAfter: { tx in
          let read = try tx.values(SQL(trusted: Self.row)) as [String]
          try #require(read == ["7"])
        }
      ) {
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        try file.truncate(atOffset: 0)
        try file.write(contentsOf: Data(contentsOf: backup))
        try file.close()
        let asking = Task { await Program().askEachReader(of: db, Self.row) }
        // a read finds no reader free once the other three have begun theirs
        var isNoneFree = false
        try await until(
          { isNoneFree },
          after: {
            do { try await db.read(within: .milliseconds(20)) { _ in } } catch SQLiteError.timedOut
            {
              isNoneFree = true
            }
          }, awaiting: "the three readers that are not held to have a read of askEachReader each")
        asking.cancel()
        return await asking.value
      }
      #expect(!answer.contains("7"))
      #expect(
        answer.contains { $0.hasPrefix("-- not all readers") },
        "the answer that lacks the row: \(answer)")
      try await db.closeWithEveryFileThere()
      #expect(
        await Program().askEachReader(of: db, Self.row).contains { $0.hasPrefix(Self.notKnown(0)) })
    }
  }

  @Test func anAnswerIsWholeWhereOneReaderAloneCannotBegin() async throws {
    try await withScratch { folder in
      let db = try await databaseWithItsLogCut(folder, readersHavingTheRow: 3)
      let answer = try await answerOfAllReaders(of: db, to: Self.row)
      #expect(answer.contains("7"))
      let failed = answer.filter { $0 != "7" }
      #expect(failed.count == 1, "\(answer)")
      #expect(failed.allSatisfy { $0.hasPrefix("-- a reader failed: SQLite failed (522): ") })
    }
  }

  /// By what README has a program ask before it closes: with many rows since the copy the highest key alone looks right.
  @Test(arguments: [0, 1, 5, 30, 200])
  func theHighestKeyOrTheCheckBeforeACloseTellsOfAnOlderCopyOverTheFile(_ rowsSince: Int)
    async throws
  {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let text = String(repeating: "x", count: 60)
      func add(_ keys: ClosedRange<Int>) async throws {
        for key in keys {
          try await db.write { tx in
            try tx.execute("INSERT INTO \"n\" (\"id\", \"body\") VALUES (\(key), \(text))")
          }
        }
      }
      try await db.write { tx in
        try tx.execute(
          "CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT NOT NULL) STRICT")
      }
      try await add(1...200)
      let backup = folder.appending(path: "backup.db")
      try await db.writeCopy(to: backup.path)
      try await add(201...600)
      try await db.emptyWriteAheadLog()
      let file = try FileHandle(forWritingTo: folder.appending(path: "test.db"))
      defer { try? file.close() }
      try file.truncate(atOffset: 0)
      try file.write(contentsOf: Data(contentsOf: backup))
      if rowsSince > 0 { try await add(601...600 + rowsSince) }
      let isTold: Bool
      do {
        isTold = try await db.read { tx in
          let highest = try tx.oneValue("SELECT max(\"id\") FROM \"n\"") as Int
          let lines = try tx.values("SELECT \"quick_check\" FROM pragma_quick_check") as [String]
          return highest < 600 + rowsSince || lines != ["ok"]
        }
      } catch SQLiteError.failed(let failure) { isTold = failure.isOfDamagedFiles }
      #expect(isTold)
      await db.closeGivingUpLostFiles()
    }
  }

  /// While all readers are held a look can only wait, and it is `stopWork()` that lets them go here.
  @Test func theWorkStopsBeforeTheNextLookWhereALossIsKnown() async throws {
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
      _ = try await db.lostFiles()
      try await withHolds { holds in
        let held = try await holds.reads(db.readerCount, of: db)
        var program = Program()
        program.underWay = { held.release() }
        #expect(
          try await program.saveIfAFileIsLost(
            from: db, remembering: DamageThatACheckFound(), into: folder.path))
        let did = await program.seen.did
        #expect(did.first == "stopped the work", "it did: \(did)")
        // throws where a look waited until the holds gave up by themselves
        try await held.end()
      }
      await db.closeGivingUpLostFiles()
    }
  }

  @Test func aLineOfACheckStopsTheWorkAndHasNoCopyWritten() async throws {
    try await withScratch { folder in
      let saved = folder.appending(path: "saved")
      try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
      let (db, program, check) = (
        try await freshDatabase(folder), Program(), DamageThatACheckFound()
      )
      await check.note("row 1 missing from index i")
      await check.note("a second line")
      #expect(
        try await program.saveIfAFileIsLost(from: db, remembering: check, into: saved.path))
      let did = await program.seen.did
      try #require(did.count == 2, "it did: \(did)")
      #expect(did[0] == "stopped the work")
      #expect(did[1].contains("No copy was written"), "it told: \(did[1])")
      #expect(
        did[1].hasSuffix("It has seen this: row 1 missing from index i"), "it told: \(did[1])")
      #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [])
      try await db.closeWithEveryFileThere()
    }
  }

  /// The five that README's steps for a person go by, with what makes each.
  enum WordsOfTheSteps: String, CaseIterable, CustomTestStringConvertible {
    case missing = "nothing is at"
    case replaced = "another file is at"
    case emptied = "was emptied"
    case back = "then no file was lost any more"
    case notAnswered = "the system did not say whether"
    var testDescription: String { rawValue }
  }

  /// Both functions that tell of a loss go by `db.lossMet`'s own words, which a person looks for by those that the steps name.
  @Test(arguments: WordsOfTheSteps.allCases)
  func aProgramTellsOfALossInTheWordsThatTheStepsLookFor(_ words: WordsOfTheSteps) async throws {
    let readme = try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
    let section = try #require(
      readme.split(separator: "\n## ").first {
        $0.hasPrefix("Watch the files of an open database\n")
      })
    let steps = try #require(
      section.range(of: "\nThese steps are for the person who is told."),
      "README has no beginning of the person's steps")
    let asOneLine = section[steps.lowerBound...].split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    #expect(asOneLine.contains("\"\(words.rawValue)\""), "README's steps name no such words")
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      switch words {
      case .missing, .back, .notAnswered:
        try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
        if words == .back {
          _ = try await db.lostFiles()
          try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
        }
        if words == .notAnswered {
          _ = try await db.lostFiles()
          try await refusingTheLookForLostFiles(on: db) {
            _ = await #expect(throws: SQLiteError.self) { try await db.lostFiles() }
          }
        }
      case .replaced:
        try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
        try Data("another".utf8).write(to: URL(filePath: path))
      case .emptied: try #require(unsafe truncate(path, 0) == 0)
      }
      let program = Program()
      #expect(
        try await program.saveIfAFileIsLost(
          from: db, remembering: DamageThatACheckFound(), into: folder.path))
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      await shown.tellOfMore(in: db)
      let told = await program.seen.did.dropFirst()
      #expect(told.count == 2, "it told: \(told)")
      #expect(told.allSatisfy { $0.contains(words.rawValue) }, "it told: \(told)")
      await db.closeGivingUpLostFiles()
    }
  }

  /// By README's `LossesShown`, from the loss to the close, where the files were only away for a while.
  @Test func aProgramWorksAgainAndClosesOnceAPersonHasSaidThatNothingWasLost() async throws {
    try await withScratch { folder in
      let path = folder.appending(path: "test.db").path
      let (db, program, check) = (
        try await freshDatabase(folder), Program(), DamageThatACheckFound()
      )
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      await shown.tellOfMore(in: db)
      #expect(await program.seen.did == [], "nothing was lost yet")
      func move(_ end: String, away: Bool) throws {
        let (here, there) = (path + end, path + ".away" + end)
        try FileManager.default.moveItem(
          atPath: away ? here : there, toPath: away ? there : here)
      }
      func last() async -> String { await program.seen.did.last ?? "nothing" }

      try move("", away: true)
      #expect(
        try await program.saveIfAFileIsLost(from: db, remembering: check, into: folder.path))
      await shown.tellOfMore(in: db)
      #expect(await last().hasPrefix("told: Loss 1: "))
      let toldOnce = await program.seen.did.count
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      #expect(await program.seen.did.count == toldOnce, "the same loss is told once")

      #expect(await !shown.forgetOnAPersonsWord(1, in: db))
      #expect(await last().contains("a file is lost now"))
      #expect(await !shown.forgetOnAPersonsWord(2, in: db))
      #expect(await last().contains("no loss 2 is remembered"))

      // the log is away too for a moment, which the person was not shown
      try move("-wal", away: true)
      _ = try await db.lostFiles()
      try move("-wal", away: false)
      try move("", away: false)
      #expect(await !shown.forgetOnAPersonsWord(1, in: db))
      let two = await program.seen.did.suffix(2)
      #expect(two.first?.hasPrefix("told: Loss 2: ") == true, "it told: \(two)")
      #expect(two.last?.contains("for loss 2") == true, "it told: \(two)")
      #expect(db.lossMet != nil)

      #expect(await shown.forgetOnAPersonsWord(2, in: db))
      #expect(db.lossMet == nil)
      #expect(
        try await !program.saveIfAFileIsLost(from: db, remembering: check, into: folder.path))
      #expect(await !shown.forgetOnAPersonsWord(2, in: db), "a word counts once")

      // the same loss again is another one, with another number
      try move("", away: true)
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      #expect(await last().hasPrefix("told: Loss 3: "))
      try move("", away: false)
      #expect(await shown.forgetOnAPersonsWord(3, in: db))
      try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
      #expect(await db.close() == .closed)
      #expect(try await rows(ofDatabaseAt: path) == [7])
    }
  }

  /// A look that found the log gone and was not told of the database's own file throws, and the loss is told by the same call.
  @Test func aLossIsToldByTheVeryCallWhoseLookFoundItAndThrew() async throws {
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      let (program, check) = (Program(), DamageThatACheckFound())
      try await refusingTheLookForLostFiles(on: db) {
        // no file is lost yet, and the loop is told of the failure
        await #expect(throws: SQLiteError.self) {
          _ = try await program.saveIfAFileIsLost(from: db, remembering: check, into: folder.path)
        }
        #expect(await program.seen.did == [])
        try FileManager.default.moveItem(atPath: path + "-wal", toPath: path + "-wal.away")
        #expect(
          try await program.saveIfAFileIsLost(from: db, remembering: check, into: folder.path))
      }
      let did = await program.seen.did
      try #require(did.count == 2, "it did: \(did)")
      #expect(did[0] == "stopped the work")
      #expect(did[1].contains("No copy was written"), "it told: \(did[1])")
      #expect(did[1].contains("nothing is at `\(path)-wal` any more"), "it told: \(did[1])")
      await db.closeGivingUpLostFiles()
    }
  }

  /// The person is told by `db.lossMet`, which has the files of now, and in one sentence what to do.
  @Test func aWordGivenWhileFilesAreLostIsRefusedInOneSentenceWithTheNumberToGoBy() async throws {
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      let program = Program()
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      try FileManager.default.moveItem(atPath: path + "-wal", toPath: path + "-wal.away")
      try FileManager.default.moveItem(atPath: path + "-shm", toPath: path + "-shm.away")
      #expect(await !shown.forgetOnAPersonsWord(1, in: db))
      let told = await program.seen.did
      try #require(told.count == 3, "it told: \(told)")
      #expect(told[1].hasPrefix("told: Loss 2: "), "it told: \(told[1])")
      for end in ["", "-wal", "-shm"] {
        #expect(told[1].contains("nothing is at `\(path)\(end)` any more"), "it told: \(told[1])")
      }
      #expect(told[1].components(separatedBy: "https://").count == 2, "it told: \(told[1])")
      #expect(
        told[2]
          == "told: Nothing was forgotten, and the work does not begin: a file is lost now. Take the steps again from the first, for loss 2."
      )
      await db.closeGivingUpLostFiles()
    }
  }

  /// The answer to a person's word is on its way back to `LossesShown` while a look finds the next loss, which is shown before it arrives.
  @Test(arguments: [true, false])
  func aLossFoundAsTheOneBeforeIsForgottenIsToldAnewAndHoldsUpTheWork(_ isShownByThen: Bool)
    async throws
  {
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      let program = Program()
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      func move(_ file: String, away: Bool) throws {
        let (here, there) = (file, file + ".away")
        try FileManager.default.moveItem(
          atPath: away ? here : there, toPath: away ? there : here)
      }
      try move(path, away: true)
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      try move(path, away: false)
      // the one that is shown by then is another loss, as the same one is told anew only once the answer has arrived
      let lostSince = isShownByThen ? path + "-wal" : path

      let executor = HoldsTheAnswerOfAForgetting(of: db)
      let returnedTrue = try await withHolds { holds in
        let latch = holds.latch()
        let writeBefore = holds.task {
          try await db.readToRescueRowsByTheWriter { _ in try latch.hold() }
        }
        try await latch.waitEntered()
        let word = Task(executorPreference: executor) {
          await shown.forgetOnAPersonsWord(1, in: db)
        }
        do {
          try await until({ executor.taskWaits }, awaiting: "the word to wait for the write")
          latch.release()
          try await writeBefore.value
          try await until({ executor.hasHeld }, awaiting: "the loss to be forgotten")
          try #require(db.lossMet == nil)
          try move(lostSince, away: true)
          _ = try await db.lostFiles()
          if isShownByThen { await shown.tellOfMore(in: db) }
        } catch {
          latch.release()
          executor.release()
          _ = await word.value
          throw error
        }
        executor.release()
        return await word.value
      }
      #expect(!returnedTrue)

      // the one that was shown before the answer arrived is told a second time
      let last = isShownByThen ? 3 : 2
      let told = await program.seen.did
      try #require(told.count == last + 1, "it told: \(told)")
      for number in 2...last {
        #expect(told[number - 1].hasPrefix("told: Loss \(number): "), "it told: \(told)")
      }
      #expect(
        told[last].hasPrefix("told: Loss 1 is forgotten on your word, but the work does not begin"),
        "it told: \(told)")
      #expect(told[last].hasSuffix("for loss \(last)."), "it told: \(told)")
      await shown.tellOfMore(in: db)
      #expect(await program.seen.did.count == last + 1, "nothing is told that has a number by now")
      for number in 1..<last {
        #expect(
          await !shown.forgetOnAPersonsWord(number, in: db),
          "the number \(number), from before the word, counts no more")
      }

      try move(lostSince, away: false)
      #expect(await shown.forgetOnAPersonsWord(last, in: db))
      try await db.closeWithEveryFileThere()
    }
  }

  /// The second message is of the loss that the word forgets, shown while the word waits, and the later loss is equal to it.
  @Test func aLossEqualToOneShownWhileAPersonsWordWaitedIsToldUnderANumberOfItsOwn() async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let log = folder.appending(path: "test.db").path + "-wal"
      let program = Program()
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      func loseTheLog(andThen look: () async throws -> Void) async throws {
        try FileManager.default.moveItem(atPath: log, toPath: log + ".away")
        _ = try await db.lostFiles()
        try await look()
        try FileManager.default.moveItem(atPath: log + ".away", toPath: log)
      }
      try await loseTheLog { await shown.tellOfMore(in: db) }

      let executor = HoldsTheAnswerOfAForgetting(of: db)
      let returnedTrue = try await withHolds { holds in
        let latch = holds.latch()
        let writeBefore = holds.task {
          try await db.readToRescueRowsByTheWriter { _ in try latch.hold() }
        }
        try await latch.waitEntered()
        let word = Task(executorPreference: executor) {
          await shown.forgetOnAPersonsWord(1, in: db)
        }
        do {
          try await until({ executor.taskWaits }, awaiting: "the word to wait for the write")
          _ = try await db.lostFiles()
          await shown.tellOfMore(in: db)
          latch.release()
          try await writeBefore.value
          try await until({ executor.hasHeld }, awaiting: "the loss to be forgotten")
        } catch {
          latch.release()
          executor.release()
          _ = await word.value
          throw error
        }
        executor.release()
        return await word.value
      }
      #expect(returnedTrue)
      let before = await program.seen.did
      try #require(before.count == 3, "it told: \(before)")
      #expect(before[1].hasPrefix("told: Loss 2: "), "it told: \(before)")

      try await loseTheLog {}
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      let told = await program.seen.did
      try #require(told.count == 4, "it told: \(told)")
      #expect(told[3].hasPrefix("told: Loss 3: "), "it told: \(told)")
      #expect(
        await !shown.forgetOnAPersonsWord(2, in: db), "a number that was told before the loss")
      #expect(await shown.forgetOnAPersonsWord(3, in: db))
      try await db.closeWithEveryFileThere()
    }
  }

  @Test func aPersonsWordForgetsNothingWhereTheLookFails() async throws {
    try await withScratch { folder in
      let (db, path) = (try await freshDatabase(folder), folder.appending(path: "test.db").path)
      let program = Program()
      let shown = LossesShown(tellAPerson: program.tellAPerson)
      try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
      _ = try await db.lostFiles()
      await shown.tellOfMore(in: db)
      try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
      try await refusingTheLookForLostFiles(on: db) {
        #expect(await !shown.forgetOnAPersonsWord(1, in: db))
      }
      let told = await program.seen.did.last
      #expect(told?.contains("could not be asked") == true, "it told: \(told ?? "nothing")")
      #expect(await shown.forgetOnAPersonsWord(1, in: db))
      try await db.closeWithEveryFileThere()
    }
  }

  @Test(arguments: [
    // the stop time, what passed since the SIGTERM, a copy, the busyTimeout, what is left
    (120, 8, 5, 10, 77), (90, 60, 10, 10, -10), (90, 80, 5, 10, -25), (30, 0, 1, 2, 7),
  ])
  func theTimeForTheReadsIsTheTimeLeftLessACopyOneBusyTimeoutAndTwentySeconds(
    _ stopTime: Int, _ passed: Int, _ copy: Int, _ busyTimeout: Int, _ left: Int
  ) {
    let theSignal = ContinuousClock.now
    #expect(
      Program().timeForTheReads(
        from: theSignal + .seconds(passed), before: theSignal + .seconds(stopTime),
        copyLasts: .seconds(copy), busyTimeout: .seconds(busyTimeout)) == .seconds(left))
  }

  // iOS starts no other program, and so has no exit test.
  #if !os(iOS)
    /// What a program meets on its way from the SIGTERM to its end.
    enum OnTheWayToTheEnd: String, CaseIterable, Codable, CustomTestStringConvertible {
      case aWrittenIndex =
        "nothing, and a check alone would call its full-text index wrong, as another connection wrote to it"
      case aRowThatBreaksARule = "the check names a row that breaks a rule of its table"
      case logLostAsTheWorkStops =
        "the log is deleted and the file written over as the work stops, and one reader alone has a row"
      case writtenOver =
        "an older copy was written over the file, and rows were added since, so that the highest key looks right"
      case hiddenByTheMemory =
        "an older copy of the same length was written over the file, and each reader has the newer pages in its memory"
      case hiddenShorterCopy = "the same with an older copy of a shorter database"
      case hiddenNotInWAL = "the same with an older copy that is not in WAL"
      case behindAHundredExcusedLines =
        "an older copy was written over the file, and a hundred excused lines stand before what the check says of it"
      case aHundredExcusedLines = "the check says nothing but more than a hundred excused lines"
      case aLowerKey = "the highest key is lower than it was"
      case theCheckFails =
        "the question for a highest key fails, as its table is not there, and so the check is not asked"
      case lostBeforeTheClose =
        "the file is moved away as the program gathers its keys, and is back as it gathers its rows"
      case logLostBeforeTheClose = "the log is deleted as the program gathers its keys"
      case theLookThrows = "the look for lost files throws"
      var testDescription: String { rawValue }

      var status: Int32 {
        [.aWrittenIndex, .aRowThatBreaksARule, .aHundredExcusedLines].contains(self) ? 0 : 75
      }
      var isHidden: Bool {
        [.hiddenByTheMemory, .hiddenShorterCopy, .hiddenNotInWAL].contains(self)
      }
      /// In what the person is told, each at the beginning of a message.
      var told: [String] {
        switch self {
        case .aWrittenIndex: []
        case .aRowThatBreaksARule:
          ["The database was closed, and its check says: CHECK constraint failed in ruled"]
        case .aHundredExcusedLines:
          [
            "The database was closed, and its check says: CHECK constraint failed in ruled; CHECK constraint failed in ruled; CHECK constraint failed in ruled; CHECK constraint failed in ruled; CHECK constraint failed in ruled; and 145 more of these kinds"
          ]
        case .behindAHundredExcusedLines:
          ["Until its end it has seen this: non-TEXT value in b.v"]
        case .theLookThrows: ["Which files are lost could not be asked"]
        case .theCheckFails:
          ["Until its end it has seen this: the file at "]
        case .hiddenNotInWAL: ["Until its end it has seen this: the file at "]
        case .hiddenByTheMemory:
          [
            "Until its end it has seen this: SELECT max(\"id\") FROM \"long\" gives 300, and gave 301 before"
          ]
        case .hiddenShorterCopy:
          [
            "Until its end it has seen this: SELECT max(\"id\") FROM \"long\" gives 100, and gave 301 before"
          ]
        case .logLostAsTheWorkStops, .writtenOver, .aLowerKey, .lostBeforeTheClose,
          .logLostBeforeTheClose:
          ["Until its end it has seen this: "]
        }
      }
    }

    /// Every row that is written breaks the CHECK of the table. `row`: its values as SQL, in which `i` is the number of the row, from 1.
    private static func breakARule(
      of table: String, byRowsOf row: String, times count: Int, in folder: URL
    ) async throws {
      let wrote = try await shell(
        """
        sqlite3 test.db <<'END'
        PRAGMA ignore_check_constraints = 1;
        WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(count))
        INSERT INTO "\(table)" SELECT \(row) FROM n;
        END
        """, in: folder)
      try #require(wrote == "", "sqlite3 printed \(wrote)")
    }

    /// The last page of a table was freed, and is the last of another one since, with the same keys. The older copy gives it back its rows
    /// of the first, whose tables the log names both anew: every tree is whole, and the highest keys look right. The values are of the
    /// wrong type alone, and 150 rows with lower keys, each of which breaks the CHECK of that table, stand before them.
    private static func writeAnOlderCopyOverAPageThatChangedItsTable(
      of db: SQLiteDatabase, in folder: URL
    ) async throws {
      // ten rows fill a page
      let text = String(repeating: "n", count: 380)
      @Sendable func add(_ keys: ClosedRange<Int>, toA: Bool, _ tx: SQLiteWriteTx) throws {
        for key in keys {
          if toA {
            try tx.execute("INSERT INTO \"a\" VALUES (\(key), \(key), \(text))")
          } else {
            try tx.execute("INSERT INTO \"b\" VALUES (\(key), \("b"), \(text))")
          }
        }
      }
      try await db.write { tx in
        try tx.execute(
          "CREATE TABLE \"a\" (\"id\" INTEGER PRIMARY KEY, \"v\" INT, \"w\" TEXT) STRICT")
        // The excused lines and the damage are in this one table, whose rows a check reads in the order of their keys. Which
        // of two tables it reads first hangs on a hash table of SQLite's, whose size is what the system's allocator gives.
        try tx.execute(
          "CREATE TABLE \"b\" (\"id\" INTEGER PRIMARY KEY CHECK (\"id\" > 150), \"v\" TEXT, \"w\" TEXT) STRICT"
        )
        try add(1...160, toA: true, tx)
      }
      try await breakARule(of: "b", byRowsOf: "i, 'b', '\(text)'", times: 150, in: folder)
      try await db.emptyWriteAheadLog()
      try #require(try await shell("cp test.db before", in: folder) == "")
      try await db.write { tx in
        try tx.execute("DELETE FROM \"a\" WHERE \"id\" > 150")
        try add(151...160, toA: false, tx)
      }
      try await db.emptyWriteAheadLog()
      try #require(try await shell("cat before > test.db", in: folder) == "")
      try await db.write { tx in
        try add(161...180, toA: false, tx)
        try add(201...220, toA: true, tx)
      }
      let lines = try await shell(
        """
        mkdir look; cp test.db test.db-wal look; cd look
        sqlite3 test.db 'PRAGMA quick_check' | uniq -c | sed 's/^ *//'
        sqlite3 test.db 'PRAGMA quick_check(100000)' | uniq -c | sed 's/^ *//'
        """, in: folder)
      try #require(
        lines == """
          100 CHECK constraint failed in b
          150 CHECK constraint failed in b
          10 non-TEXT value in b.v

          """,
        "ten values behind 150 excused lines tell the older copy, and the check says \(lines)")
    }

    /// Far more lines than may be kept, each of them long, for every one of which SQLite reads one row.
    @Test func theAnswerOfACheckOfAHundredThousandLinesIsShortAndItsMemoryFollowsNone() async throws
    {
      try await withScratch { folder in
        let db = try await freshDatabase(folder)
        let name = String(repeating: "r", count: 1000)
        try await db.write { tx in
          try tx.execute(
            "CREATE TABLE \(identifier: name) (\"x\" INTEGER CHECK (\"x\" > 0)) STRICT")
        }
        try await Self.breakARule(of: name, byRowsOf: "0", times: 100_000, in: folder)
        try await db.closeWithEveryFileThere()
        await #expect(processExitsWith: .success) {
          [path = folder.appending(path: "test.db").path as String] in
          let db = try SQLiteDatabase(path: path, file: .mustExist)
          let program = Program()
          let one: SQL = "SELECT \"quick_check\" FROM pragma_quick_check(100)"
          _ = try await db.read { tx in try tx.values(one) as [String] }
          let before = try mostMemory()
          let answer = try await db.read { tx in try program.answerOfTheCheck("quick_check", by: tx)
          }
          let more = try mostMemory() - before
          #expect(answer.damage == nil)
          #expect(answer.excused.count == 6)
          #expect(answer.excused.last == "and 99995 more of these kinds")
          // the lines are 100 MB
          #expect(more < 20_000, "it took \(more) kB more, and the lines are 100,000 kB")
          try await db.closeWithEveryFileThere()
        }
      }
    }

    /// By README's `stopTheWorkAndEnd`, in a process of its own.
    @Test(arguments: OnTheWayToTheEnd.allCases)
    func aProgramThatIsToldToEndClosesAWholeDatabaseAndGivesTheRowsOfAnyOther(
      _ met: OnTheWayToTheEnd
    ) async throws {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        await #expect(processExitsWith: .exitCode(met.status)) {
          [folder = folder as URL, met = met as OnTheWayToTheEnd] in
          let (path, backup) = (
            folder.appending(path: "test.db").path, folder.appending(path: "old")
          )
          // an older copy that is not in WAL is refused once the whole of it has passed
          let db = try await freshDatabase(
            folder, busyTimeout: met == .hiddenNotInWAL ? .seconds(1) : .seconds(10))
          let text = String(repeating: "n", count: 3500)
          func add(_ keys: ClosedRange<Int>) async throws {
            try await db.write { tx in
              for key in keys {
                try tx.execute("INSERT INTO \"long\" (\"id\", \"note\") VALUES (\(key), \(text))")
              }
            }
          }
          try await db.write { tx in
            try tx.execute(
              "CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL) STRICT")
            try tx.execute("CREATE TABLE \"ruled\" (\"x\" INTEGER CHECK (\"x\" > 0)) STRICT")
          }
          if met.isHidden {
            // so few that a reader has all of them in its memory at once
            try await add(1...(met == .hiddenShorterCopy ? 100 : 300))
          } else {
            try await add(1...1000)
          }
          try await db.writeCopy(to: backup.path)
          if met == .writtenOver { try await add(1001...1400) }
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
          @Sendable func writeTheOldCopyOverTheFile() throws {
            let file = try FileHandle(forWritingTo: URL(filePath: path))
            try file.truncate(atOffset: 0)
            try file.write(contentsOf: Data(contentsOf: backup))
            try file.close()
          }
          var program = Program(told: folder.appending(path: "told"))
          switch met {
          case .aLowerKey, .theCheckFails, .lostBeforeTheClose, .theLookThrows: break
          case .logLostBeforeTheClose: try await db.emptyWriteAheadLog()
          case .aWrittenIndex:
            try await db.write { tx in
              try tx.execute("CREATE VIRTUAL TABLE \"words\" USING fts5(\"word\")")
              try tx.execute("INSERT INTO \"words\" (\"word\") VALUES ('one')")
            }
            // whichever reader is asked at the end remembers the index as it is now
            let check: SQL = "SELECT \"quick_check\" FROM pragma_quick_check"
            try await withReadersHeld(
              db.readerCount, of: db, eachAfter: { tx in _ = try tx.values(check) as [String] }
            ) {}
            try await db.write { tx in
              try tx.execute("INSERT INTO \"words\" (\"word\") VALUES ('two')")
            }
          case .aRowThatBreaksARule:
            let wrote = try await shell(
              "sqlite3 test.db 'PRAGMA ignore_check_constraints = 1; INSERT INTO \"ruled\" VALUES (0)'",
              in: folder)
            try #require(wrote == "", "sqlite3 printed \(wrote)")
          case .logLostAsTheWorkStops:
            try await db.emptyWriteAheadLog()
            program.underWay = {
              do {
                try FileManager.default.removeItem(atPath: path + "-wal")
                try writeTheOldCopyOverTheFile()
              } catch { Issue.record("the loss as the work stops failed with \(error)") }
            }
          case .aHundredExcusedLines:
            try await Self.breakARule(of: "ruled", byRowsOf: "0", times: 150, in: folder)
          case .behindAHundredExcusedLines:
            try await Self.writeAnOlderCopyOverAPageThatChangedItsTable(of: db, in: folder)
          case .hiddenByTheMemory, .hiddenShorterCopy, .hiddenNotInWAL:
            if met != .hiddenNotInWAL {
              try #require(
                try await shell("sqlite3 old 'PRAGMA journal_mode = WAL'", in: folder) == "wal\n")
            }
            if met == .hiddenShorterCopy { try await add(101...300) }
            try await db.write { tx in
              try tx.execute("UPDATE \"long\" SET \"id\" = 301 WHERE \"id\" = 300")
            }
            try await db.emptyWriteAheadLog()
            let all: SQL = "SELECT \"x\" FROM \"t\""
            let check: SQL = "SELECT \"quick_check\" FROM pragma_quick_check"
            try await withReadersHeld(
              db.readerCount, of: db,
              eachAfter: { tx in
                _ = try tx.values(all) as [Int]
                _ = try tx.values(check) as [String]
              }
            ) {}
            try writeTheOldCopyOverTheFile()
          case .writtenOver:
            try await db.emptyWriteAheadLog()
            try writeTheOldCopyOverTheFile()
            try await add(1401...1430)
            for end in ["", "-wal"] {
              try FileManager.default.copyItem(
                atPath: path + end, toPath: folder.appending(path: "then" + end).path)
            }
          }
          try await withHolds { [program] holds in
            // so that what the program reads before its end is read by the one reader that has the row 7
            let held = try await holds.reads(
              met == .logLostAsTheWorkStops ? db.readerCount - 1 : 0, of: db)
            if met == .logLostAsTheWorkStops {
              let row = try await db.read { tx in try tx.values("SELECT \"x\" FROM \"t\"") as [Int]
              }
              try #require(row == [7])
            }
            let theKill = ContinuousClock.now + .seconds(patienceInSeconds)
            let mostOfATurn =
              program.timeForTheReads(
                from: .now, before: theKill, copyLasts: .zero, busyTimeout: db.busyTimeout) / 4
              - db.busyTimeout
            let end: () async -> Never = {
              await program.stopTheWorkAndEnd(
                db, at: path, remembering: DamageThatACheckFound(), watching: Task {},
                highestKeys: {
                  if met == .logLostBeforeTheClose {
                    do { try FileManager.default.removeItem(atPath: path + "-wal") } catch {
                      Issue.record("the loss of the log before the close failed with \(error)")
                    }
                  }
                  if met == .lostBeforeTheClose {
                    do {
                      try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
                    } catch { Issue.record("the loss before the close failed with \(error)") }
                  }
                  let highest =
                    met.isHidden
                    ? 301
                    : [.aLowerKey: 1001, .theLookThrows: 1001, .writtenOver: 1430][met] ?? 1000
                  let table = met == .theCheckFails ? "gone" : "long"
                  return [("SELECT max(\"id\") FROM \"\(table)\"", highest)]
                },
                rows: { eachTurn in
                  held.release()
                  #expect(eachTurn > .zero, "the time of one turn")
                  #expect(
                    eachTurn <= mostOfATurn,
                    "one turn has a quarter of the time for the reads, less one busyTimeout")
                  if met == .lostBeforeTheClose {
                    do {
                      try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
                    } catch { Issue.record("the way back to the path failed with \(error)") }
                  }
                  return ([Self.rowOfT(7)], "The keys: t 7")
                },
                before: theKill, copyLasts: .zero,
                into: [folder.appending(path: "saved").path])
            }
            if met == .theLookThrows {
              try await refusingTheLookForLostFiles(on: db) { await end() }
            } else {
              await end()
            }
          }
        }

        let note = folder.appending(path: "told").path
        let told =
          FileManager.default.fileExists(atPath: note)
          ? try String(contentsOfFile: note, encoding: .utf8).split(separator: "\n") : []
        for words in met.told {
          #expect(told.contains { $0.hasPrefix(words) }, "it told: \(told)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: saved.path)
        if met.status == 0 {
          #expect(told.count == met.told.count, "it told: \(told)")
          #expect(names == [])
          #expect(Self.contents(at: path)[1] == nil, "the close leaves no log")
          #expect(try await rows(ofDatabaseAt: path) == [7])
          return
        }
        #expect(told.contains("The keys: t 7"), "it told: \(told)")
        // where readers have the row, and the file has it not
        if met == .logLostAsTheWorkStops || met.isHidden {
          let given = try #require(
            names.first { $0.hasSuffix("-readers.sql") }, "it wrote \(names)")
          #expect(
            try String(contentsOf: saved.appending(path: given), encoding: .utf8)
              .contains("\nINSERT INTO \"t\" (\"x\") VALUES (7);\n"),
            "the row that is in the memory of readers alone, out of which a read before the look, or a check by one of them, can take it"
          )
        }
        if met == .lostBeforeTheClose {
          #expect(told.contains { $0.contains("nothing is at") }, "it told: \(told)")
        }
        if met == .logLostBeforeTheClose {
          #expect(told.contains { $0.contains("test.db-wal") }, "it told: \(told)")
        }
        if met == .theLookThrows {
          #expect(
            !told.contains { $0.contains("and gave 1001 before") },
            "the questions were asked, though the look threw: \(told)")
        }
        if met == .theCheckFails {
          #expect(
            Self.contents(at: path)[1]?.isEmpty == false, "a close would have deleted the log")
        }
        if met == .writtenOver {
          #expect(
            Self.contents(at: path) == Self.contents(at: folder.appending(path: "then").path),
            "a close would have copied the log into the file")
        }
      }
    }

    /// By README's `stopTheWorkAndEnd`. The other database is moved to the path while the program gathers its keys, and the log and the
    /// `-shm` file stay where they are. An open of that path shares no list of locks with the database: its close would copy the
    /// log into the other file and delete it.
    @Test(arguments: [true, false])
    func
      aProgramWhoseFileWasReplacedAsItStoppedGivesItsRowsAndLeavesTheOtherFileAndTheLogAsTheyWere(
        theOtherIsInWAL: Bool
      ) async throws
    {
      try await withScratch { folder in
        let path = folder.appending(path: "test.db").path
        for name in ["saved", "then"] {
          try FileManager.default.createDirectory(
            at: folder.appending(path: name), withIntermediateDirectories: false)
        }
        let mode = theOtherIsInWAL ? "wal" : "delete"
        let made = try await shell(
          """
          sqlite3 other.db 'PRAGMA journal_mode = \(mode)' \
            'CREATE TABLE "t" ("x" INTEGER) STRICT' 'INSERT INTO "t" VALUES (100)'
          cp other.db then/test.db
          """, in: folder)
        try #require(made == mode + "\n")
        await #expect(processExitsWith: .exitCode(75)) { [folder = folder as URL] in
          let path = folder.appending(path: "test.db").path
          let db = try await freshDatabase(folder)
          try await db.emptyWriteAheadLog()
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
          await Program(told: folder.appending(path: "told")).stopTheWorkAndEnd(
            db, at: path, remembering: DamageThatACheckFound(), watching: Task {},
            highestKeys: {
              do {
                for end in ["-wal", "-shm"] {
                  try FileManager.default.copyItem(
                    atPath: path + end, toPath: folder.appending(path: "then/test.db" + end).path)
                }
                try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
                try FileManager.default.moveItem(
                  atPath: folder.appending(path: "other.db").path, toPath: path)
              } catch { Issue.record("the other file could not be put at the path: \(error)") }
              return [("SELECT max(\"x\") FROM \"t\"", 7)]
            },
            rows: { _ in ([Self.rowOfT(7)], "The keys: t 7") },
            before: .now + .seconds(patienceInSeconds), copyLasts: .zero,
            into: [folder.appending(path: "saved").path])
        }
        let saved = folder.appending(path: "saved")
        let given = try FileManager.default.contentsOfDirectory(atPath: saved.path)
          .filter { $0.hasSuffix("-writer.sql") }
          .map { try String(contentsOf: saved.appending(path: $0), encoding: .utf8) }
        #expect(
          given.map { $0.contains("\nINSERT INTO \"t\" (\"x\") VALUES (7);\n") } == [true],
          "the program gave: \(given)")
        let then = Self.contents(at: folder.appending(path: "then/test.db").path)
        let now = Self.contents(at: path)
        #expect(now[0] == then[0], "a close would have copied the log into the other file")
        #expect(now[1] == then[1], "a close would have deleted the log")
        // the two copies of the header of its index, which each write changes, and each open that finds nobody at the file
        let headers = try [path, folder.appending(path: "then/test.db").path].map {
          try Data(contentsOf: URL(filePath: $0 + "-shm")).prefix(96)
        }
        #expect(headers[0] == headers[1], "an open would have made the -shm file anew")
        let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
        #expect(told.contains("another file is at"), "it told: \(told)")
        #expect(!told.contains("could not be opened and checked before the close"), "\(told)")
      }
    }

    /// By README's `stopTheWorkAndEnd`, whose first look finds every file, and whose second one, right after the open for the
    /// questions, finds the log lost. To have a moment between the two, the path that it is given is that of another database, which a
    /// program holds locked until the log is deleted: so the open waits, as long as a wait of the test may. The holder's last command
    /// reads a FIFO whose writing end this process alone holds, and kills the program once it has read to its end: a task closes the
    /// FIFO once the log is deleted, and where the program ends before that, the system closes it at the process's end, so the holder is
    /// killed on every way out, and as one killed it leaves the log of the other database as it was. That database is then closed by the
    /// program, with what its log had: the last expectations tell it by the log that is gone and the table that is in the file.
    @Test func aLossAsThePathIsOpenedForTheQuestionsLeavesThemUnaskedAndClosesTheSecondDatabase()
      async throws
    {
      try await withScratch { folder in
        try FileManager.default.createDirectory(
          at: folder.appending(path: "saved"), withIntermediateDirectories: false)
        await #expect(processExitsWith: .exitCode(75)) { [folder = folder as URL] in
          let held = folder.appending(path: "held.db").path
          let input = folder.appending(path: "holder-input").path
          guard unsafe mkfifo(input, 0o600) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          }
          // Opened for writing before the holder starts, over a reading end of this process's own that is closed at once: open()
          // refuses a writing end with none. From here the end is this process's, whichever way the test goes. O_CLOEXEC: the
          // holder would inherit the writing end, and its cat would never see the end of its input
          let forReading = unsafe open(input, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
          let toHolder =
            forReading >= 0 ? unsafe open(input, O_WRONLY | O_NONBLOCK | O_CLOEXEC) : -1
          guard forReading >= 0, toHolder >= 0 else {
            let code = errno
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
          }
          close(forReading)
          let holder = try Child(
            try productsFolder().appending(path: "sqlite3").path,
            arguments: [
              held, "PRAGMA locking_mode = EXCLUSIVE", "PRAGMA journal_mode = WAL",
              "CREATE TABLE \"h\" (\"x\" INTEGER) STRICT",
              // one shell, which has the input open before it says so: this process can close its end as soon as it has the line, and an
              // open of the FIFO after that would wait for a writer for good
              ".shell exec 3<'\(input)'; echo it holds the file; cat <&3; kill -KILL $PPID",
            ])
          // what sqlite3 prints of the two pragmas is held in its buffer to its end: the line comes from echo, a program of its own
          let line = try await holder.nextLine()
          try #require(
            line == "it holds the file",
            "the holder of \(held) printed \(line.debugDescription) first, wanted \"it holds the file\" from its echo: where it printed nil it ended, as sqlite3 could not open the file or run its commands; look at what it wrote to the standard error"
          )
          let db = try await freshDatabase(folder, busyTimeout: longerThanPatience)
          try await db.emptyWriteAheadLog()
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
          // Its end is seen by nobody, as stopTheWorkAndEnd ends this process. Nothing hangs on it beyond the holder's input,
          // which the system ends where this process ends before the task does
          Task {
            defer { _ = close(toHolder) }
            do {
              try await until(
                { try openPaths().contains { $0.hasSuffix("/held.db") } },
                awaiting: "the open for the questions")
              try FileManager.default.removeItem(at: folder.appending(path: "test.db-wal"))
            } catch { Issue.record("the log could not be deleted during the open: \(error)") }
          }
          await Program(told: folder.appending(path: "told")).stopTheWorkAndEnd(
            db, at: held, remembering: DamageThatACheckFound(), watching: Task {},
            highestKeys: { [("SELECT max(\"x\") FROM \"h\"", 1001)] },
            rows: { _ in ([Self.rowOfT(7)], "The keys: t 7") },
            before: .now + longerThanPatience + .seconds(patienceInSeconds), copyLasts: .zero,
            into: [folder.appending(path: "saved").path])
        }
        let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
        #expect(told.contains("test.db-wal"), "it told: \(told)")
        #expect(!told.contains("and gave 1001 before"), "a question was asked: \(told)")
        #expect(!told.contains("could not be opened and checked before the close"), "\(told)")
        #expect(
          Self.contents(at: folder.appending(path: "held.db").path)[1] == nil,
          "a database that is closed leaves no log")
        #expect(
          try await shell("sqlite3 held.db 'SELECT count(*) FROM \"h\"'", in: folder) == "0\n",
          "the table was in the log alone")
        let saved = folder.appending(path: "saved")
        let given = try FileManager.default.contentsOfDirectory(atPath: saved.path)
          .filter { $0.hasSuffix("-writer.sql") }
          .map { try String(contentsOf: saved.appending(path: $0), encoding: .utf8) }
        #expect(
          given.map { $0.contains("\nINSERT INTO \"t\" (\"x\") VALUES (7);\n") } == [true],
          "the program gave: \(given)")
      }
    }

    /// The first call of `stopWork()` is that of the task that watches the files, and returns only once the second was made. That
    /// task then goes on, as a program's does by `db.lostFiles()` each second, until it is cancelled.
    @Test func aProgramEndsWhereTheTaskThatWatchesIsInItsOwnCallOfStopWork() async throws {
      try await withScratch { folder in
        _ = await #expect(processExitsWith: .exitCode(0)) { [folder = folder as URL] in
          let db = try await freshDatabase(folder)
          let (calls, first, second) = (
            Counter(), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)
          )
          var program = Program()
          program.underWay = {
            calls.add()
            guard calls.now == 1 else {
              second.signal()
              return
            }
            first.signal()
            do {
              try await waitOffPool(for: second, awaiting: "the call of stopWork() at the SIGTERM")
            } catch {
              Issue.record(error)
              exit(1)
            }
          }
          let watching = Task { [program] in
            await program.stopWork()
            do {
              try await until(
                { Task.isCancelled }, awaiting: "the cancelling of the task that watches")
            } catch {
              Issue.record(error)
              exit(1)
            }
          }
          try await waitOffPool(
            for: first, awaiting: "the call of stopWork() by the task that watches")
          await program.stopTheWorkAndEnd(
            db, at: folder.appending(path: "test.db").path, remembering: DamageThatACheckFound(),
            watching: watching, highestKeys: { [] },
            rows: { _ in ([], "none") }, before: .now + .seconds(patienceInSeconds),
            copyLasts: .zero, into: [])
        }
      }
    }

    /// What `db.close()` has told by `.takesNoCallsAndKeepsItsFilesOpen`: the connection that writes alone is open, with files that were
    /// deleted, and the row 2 is in the log alone. `logIsMovedTo`: a folder in `folder`, where the log is not deleted.
    private static func aLossWithTheWriterLeftOpen(
      in folder: URL, deleting ends: [String] = ["", "-wal", "-shm"],
      logIsMovedTo there: String? = nil
    ) async throws -> SQLiteReasonToKeepTheLog {
      func letGo() async throws -> SQLiteLossMet? {
        let db = try await freshDatabase(folder)
        try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)") }
        try await db.emptyWriteAheadLog()
        try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
        for end in ends {
          try FileManager.default.removeItem(at: folder.appending(path: "test.db" + end))
        }
        if let there {
          try FileManager.default.moveItem(
            at: folder.appending(path: "test.db-wal"),
            to: folder.appending(path: there + "/test.db-wal"))
        }
        _ = try await db.lostFiles()
        return db.lossMet
      }
      let met = try #require(try await letGo())
      try await until(
        {
          try openPaths().count {
            $0.contains(folder.lastPathComponent) && $0.contains("/test.db-wal")
          } == 1
        }, awaiting: "the log to be open in the connection that writes alone")
      return .aFileWasLost(lossMet: met)
    }

    #if os(Linux)
      /// Which of the two deleted files has the lower number of its descriptor, by which `takeOutTheDeletedFiles` names them first. Codable,
      /// as an exit test encodes what its closure captures for the process it starts.
      enum NamedFirst: CaseIterable, Codable, CustomTestStringConvertible {
        case file, log
        var testDescription: String {
          self == .file ? "the file is named first" : "the log is named first"
        }
      }

      /// By README's `endByTheOpenFiles`. The numbers of the descriptors are the system's to give, and `takeOutTheDeletedFiles` names the
      /// files by them, so either can be named first (`namedFirst`), and the one with the lower number is. The database takes no call, and the
      /// threads of its connections touched SQLite for the last time, so nothing writes while the two are copied, and each is copied
      /// whole: the two belong together whichever is named first. SQLite says the same of a copy made where no transaction is under way,
      /// with the log copied together with the file (https://sqlite.org/howtocorrupt.html, 1.2), and README has the programs stopped
      /// and goes by the pair in which the owner of the data misses none ("Take a deleted file out of a program on Linux"). So the test
      /// asks for the two whole and together, and for each named with the path that it had, in the order of the numbers. To have that
      /// order, a number is taken before the database is opened, below both, and a descriptor of the one that is to be named first is
      /// given it once the readers are gone.
      @Test(arguments: NamedFirst.allCases)
      func aProgramWhoseDatabaseTakesNoCallsTakesTheDeletedFilesOutBeforeItEnds(
        namedFirst: NamedFirst
      )
        async throws
      {
        try await withScratch { folder in
          let saved = folder.appending(path: "saved")
          try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
          await #expect(processExitsWith: .exitCode(75)) {
            [folder = folder as URL, namedFirst = namedFirst as NamedFirst] in
            // it stays where it cannot take them out
            alarm(UInt32(patienceInSeconds))
            // a number below those of the file and the log, which a descriptor of the one to be named first is given below
            let kept = unsafe open("/dev/null", O_RDONLY | O_CLOEXEC)
            try #require(
              kept >= 0,
              "open(\"/dev/null\") failed with errno \(errno), wanted a descriptor whose number is given to the one that is to be named first"
            )
            let ownLog = folder.appending(path: "program.log")
            try Data().write(to: ownLog)
            let writesIt = try FileHandle(forWritingTo: ownLog)
            try FileManager.default.removeItem(at: ownLog)
            defer { try? writesIt.close() }
            let why = try await Self.aLossWithTheWriterLeftOpen(in: folder)
            close(kept)
            let (links, deleted) = ("/proc/self/fd", " (deleted)")
            func lowest(to name: String) throws -> Int32 {
              try #require(
                try FileManager.default.contentsOfDirectory(atPath: links).compactMap {
                  Int32($0)
                }
                .sorted().first { number in
                  (try? FileManager.default.destinationOfSymbolicLink(
                    atPath: "\(links)/\(number)"))?
                    .hasSuffix("/\(name)\(deleted)") == true
                },
                "no descriptor of this process leads to the deleted \(name)")
            }
            let (file, log) = (try lowest(to: "test.db"), try lowest(to: "test.db-wal"))
            let (first, second) = namedFirst == .file ? (file, log) : (log, file)
            // into the lowest free number, which is the one kept from before the open, as nothing below it was closed since
            let given = dup(first)
            try #require(
              given >= 0,
              "dup() of descriptor \(first) failed with errno \(errno), wanted a number below \(second), that of the other file"
            )
            try #require(
              given < second,
              "descriptor \(first) was duplicated into \(given), wanted a number below \(second), that of the other file"
            )
            await Program(told: folder.appending(path: "told")).endByTheOpenFiles(
              why, into: ["missing", "saved"].map { folder.appending(path: $0).path })
          }
          let names = try FileManager.default.contentsOfDirectory(atPath: saved.path).sorted()
          try #require(names.count == 2, "it left \(names)")
          #expect(names[0] == "do-not-open-" + names[1])
          let taken = saved.appending(path: names[1])
          let files = try FileManager.default.contentsOfDirectory(atPath: taken.path).sorted()
          #expect(files == ["test.db", "test.db-wal"])
          #expect(try await rows(ofDatabaseAt: taken.appending(path: "test.db").path) == [1, 2])
          let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
          #expect(told.contains("As this program closed its database it met this: "), "\(told)")
          let itsPath = try realPath(folder) + "/test.db"
          // the two, each with the path that it had, in the order of the numbers of their descriptors
          let copied = try #require(
            told.range(of: "Deleted, and copied into \(taken.path): "), "\(told)")
          let notCopied = try #require(
            told[copied.upperBound...].range(of: ". Not deleted, "), "\(told)")
          let named = told[copied.upperBound..<notCopied.lowerBound].components(separatedBy: "; ")
          let (fileEntry, logEntry) = (
            "test.db, which was at \(itsPath)", "test.db-wal, which was at \(itsPath)-wal"
          )
          #expect(
            named == (namedFirst == .file ? [fileEntry, logEntry] : [logEntry, fileEntry]),
            "\(told)")
          #expect(
            told.contains("\"Then see that the last rows are in what you took out\""), "\(told)")
        }
      }

      /// By README's `endByTheOpenFiles`. The link of a file that was moved says nothing of it, and only the program knows where the last
      /// rows are.
      @Test(arguments: [["", "-shm"], []])
      func aProgramWhoseLogWasMovedSaysWhereItIsBeforeItEnds(deleting ends: [String]) async throws {
        try await withScratch { folder in
          for name in ["saved", "moved", "joined"] {
            try FileManager.default.createDirectory(
              at: folder.appending(path: name), withIntermediateDirectories: false)
          }
          await #expect(processExitsWith: .exitCode(75)) {
            [folder = folder as URL, ends = ends as [String]] in
            alarm(UInt32(patienceInSeconds))
            let why = try await Self.aLossWithTheWriterLeftOpen(
              in: folder, deleting: ends, logIsMovedTo: "moved")
            await Program(told: folder.appending(path: "told")).endByTheOpenFiles(
              why, into: [folder.appending(path: "saved").path])
          }
          let saved = folder.appending(path: "saved")
          let names = try FileManager.default.contentsOfDirectory(atPath: saved.path).sorted()
          try #require(names.count == 2, "it left \(names)")
          let taken = saved.appending(path: names[1])
          let isDeleted = !ends.isEmpty
          #expect(
            try FileManager.default.contentsOfDirectory(atPath: taken.path)
              == (isDeleted ? ["test.db"] : []))
          let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
          let (file, log) = (
            try realPath(folder) + "/test.db", try realPath(folder) + "/moved/test.db-wal"
          )
          let there = try #require(told.firstRange(of: "Not deleted, "), "\(told)")
          #expect(told[there.upperBound...].contains(log), "\(told)")
          #expect(told[there.upperBound...].contains(file) != isDeleted, "\(told)")
          #expect(told.contains("test.db, which was at \(file)") == isDeleted, "\(told)")

          let joined = folder.appending(path: "joined/test.db").path
          try FileManager.default.copyItem(
            atPath: isDeleted ? taken.path + "/test.db" : file, toPath: joined)
          try FileManager.default.copyItem(atPath: log, toPath: joined + "-wal")
          #expect(try await rows(ofDatabaseAt: joined) == [1, 2])
        }
      }

      /// By README's `endByTheOpenFiles`. The path of the first folder is so long that the system takes that of the copy of the file, and
      /// refuses that of the log, which has four bytes more. A disk that is full after the file leaves the same.
      @Test func aFolderInWhichNotEveryDeletedFileIsHasANameThatSaysSo() async throws {
        try await withScratch { folder in
          let itsEnd = "/incomplete-ended-\(UUID().uuidString)/test.db"
          // PATH_MAX counts the zero byte too
          var long = folder.path
          var left = Int(PATH_MAX) - 1 - itsEnd.utf8.count - long.utf8.count
          while left > 0 {
            // a name has 255 bytes at the most, and one that is left has one at least, behind its slash
            let count = left > 257 ? 250 : min(left, 200)
            long += "/" + String(repeating: "n", count: count - 1)
            left -= count
          }
          let folders = [long, folder.appending(path: "saved").path]
          for path in folders {
            try FileManager.default.createDirectory(
              atPath: path, withIntermediateDirectories: true)
          }
          await #expect(processExitsWith: .exitCode(75)) {
            [folder = folder as URL, folders = folders as [String]] in
            alarm(UInt32(patienceInSeconds))
            let why = try await Self.aLossWithTheWriterLeftOpen(in: folder)
            await Program(told: folder.appending(path: "told")).endByTheOpenFiles(
              why, into: folders)
          }
          let names = try folders.map {
            try FileManager.default.contentsOfDirectory(atPath: $0).sorted()
          }
          try #require(names.allSatisfy { $0.count == 2 }, "it left \(names)")
          #expect(names[0][1] == "incomplete-" + names[1][1])
          let parts = try zip(folders, names).map {
            try FileManager.default.contentsOfDirectory(atPath: $0 + "/" + $1[1]).sorted()
          }
          #expect(parts == [["test.db"], ["test.db", "test.db-wal"]])
          #expect(try await rows(ofDatabaseAt: "\(folders[1])/\(names[1][1])/test.db") == [1, 2])
          let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
          #expect(
            told.contains("in \(long). A folder \(names[0][1]) there is not whole"), "\(told)")
          #expect(told.contains("copied into \(folders[1])/\(names[1][1]): "), "\(told)")
        }
      }
    #endif

    /// By README's `endByTheOpenFiles`, whose end would be the end of the last rows. Where it ends by itself the status is 75.
    @Test func aProgramThatCannotTakeTheDeletedFilesOutStays() async throws {
      try await withScratch { folder in
        _ = await #expect(processExitsWith: .exitCode(0)) { [folder = folder as URL] in
          let why = try await Self.aLossWithTheWriterLeftOpen(in: folder)
          let told = folder.appending(path: "told")
          let missing = folder.appending(path: "missing").path
          let order = CallOrder()
          Task(executorPreference: order) {
            await Program(told: told).endByTheOpenFiles(why, into: [missing])
          }
          try await until(
            {
              (try? String(contentsOf: told, encoding: .utf8))?
                .contains("This program, the process \(getpid()), stays") == true
            }, awaiting: "the message that the program stays")
          // the piece that wrote it is through by then, so the program waits, and has not ended itself
          await order.allCalled()
        }
      }
    }

    /// By README's `end`, whose first message goes to a pipe that nobody reads any more. So README has a program ignore SIGPIPE.
    @Test(arguments: [true, false])
    func aMessageThatNobodyReadsEndsTheProgramBeforeItsRowsWhereSIGPIPEIsNotIgnored(
      _ isIgnored: Bool
    ) async throws {
      try await withScratch { folder in
        let saved = folder.appending(path: "saved")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        await #expect(processExitsWith: isIgnored ? .exitCode(75) : .signal(SIGPIPE)) {
          [folder = folder as URL, isIgnored = isIgnored as Bool] in
          _ = signal(SIGPIPE, isIgnored ? SIG_IGN : SIG_DFL)
          let db = try await freshDatabase(folder)
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
          let pipe = Pipe()
          try pipe.fileHandleForReading.close()
          await Program(log: pipe.fileHandleForWriting).end(
            db, remembering: DamageThatACheckFound(), rows: [Self.rowOfT(7)],
            within: .seconds(patienceInSeconds), into: [folder.appending(path: "saved").path])
        }
        let given = try FileManager.default.contentsOfDirectory(atPath: saved.path)
          .filter { $0.hasSuffix("-writer.sql") }
          .map { try String(contentsOf: saved.appending(path: $0), encoding: .utf8) }
        #expect(
          given.map { $0.contains("\nINSERT INTO \"t\" (\"x\") VALUES (7);\n") }
            == (isIgnored ? [true] : []), "the program gave: \(given)")
      }
    }

    /// So README has the old log moved away before the file with the added rows is put at the path, also where the person had laid
    /// that log there beside the very file. The log was moved away first, another program deleted the row 7 in the file, and the
    /// program then wrote the row 8 into its log, on the page of the file that lacked the row 7 by then.
    @Test func aFileToWhichRowsWereAddedLosesThemBesideItsOldLogAndKeepsThemAlone() async throws {
      try await withScratch { folder in
        let path = folder.appending(path: "test.db").path
        let first = try await freshDatabase(folder)
        try await first.write { tx in
          for x in [1, 2, 3, 7] { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
        }
        try await first.closeWithEveryFileThere()
        // a program that uses SQLite by itself, which looks for no lost file: it writes the row 8 once it is told to go on
        try #require(unsafe mkfifo(folder.appending(path: "go").path, 0o600) == 0)
        let program = try Child(
          "/bin/sh",
          arguments: [
            "-c",
            "cd \"$1\" && exec \"$2\" test.db 'SELECT count(*) FROM \"sqlite_schema\"' '.shell echo opened; cat go' 'INSERT INTO \"t\" (\"x\") VALUES (8)' '.shell cp test.db.lost-wal log'",
            "sh", folder.path, try productsFolder().appending(path: "sqlite3").path,
          ], joiningErrors: true)
        // by the shell's line, as sqlite3 keeps its own back until it ends
        try #require(try await program.nextLine() == "opened", "it has the database open")
        for end in ["-wal", "-shm"] {
          try FileManager.default.moveItem(atPath: path + end, toPath: path + ".lost" + end)
        }
        let deleted = try await shell(
          "sqlite3 test.db 'DELETE FROM \"t\" WHERE \"x\" = 7' 'PRAGMA wal_checkpoint(TRUNCATE)' && mkdir last && cp test.db last",
          in: folder)
        #expect(deleted == "0|0|0\n")
        let wrote = try await onAThreadOfItsOwn {
          try Data("on\n".utf8).write(to: folder.appending(path: "go"))
          return try program.toItsEnd(
            within: patience, awaiting: "the end of the program that wrote the row 8")
        }
        #expect(wrote.status == 0, "\(wrote.printed)")
        let rows = "'SELECT group_concat(\"x\" ORDER BY \"x\") FROM \"t\"'"
        let added = try await shell(
          "cp log last/test.db-wal && sqlite3 last/test.db \(rows) 'PRAGMA journal_mode = DELETE' 'INSERT INTO \"t\" (\"x\") VALUES (7)' \(rows)",
          in: folder)
        #expect(
          added == "1,2,3,8\ndelete\n1,2,3,7,8\n",
          "the very file with its log, and then with the row 7 added")
        for (new, log, wanted) in [
          ("beside", "cp log beside/test.db-wal &&", "1,2,3,8"), ("alone", "", "1,2,3,7,8"),
        ] {
          let read = try await shell(
            "mkdir \(new) && cp last/test.db \(new) && \(log) sqlite3 \(new)/test.db \(rows) 'PRAGMA integrity_check'",
            in: folder)
          #expect(read == "\(wanted)\nok\n", "the file with the row 7 added, \(new)")
        }
      }
    }

    /// What befell the files of a program while one reader alone has a row in its memory.
    enum WhileARowIsInAMemoryAlone: String, CaseIterable, CustomTestStringConvertible {
      case logLost =
        "the log and the -shm file were deleted, and another program deleted the row in the file"
      case allMovedAwaySince =
        "the same, which the program had seen, and then all three were moved away"
      case replaced = "another file was moved to the path"
      case emptied = "the file was emptied"
      var testDescription: String { rawValue }
    }

    /// The copy lets go of the pages of the connection that writes it. Three readers are held, so that the fourth has the row in its
    /// memory, and is the one by which a copy would be written.
    @Test(arguments: WhileARowIsInAMemoryAlone.allCases)
    func aProgramWhoseCopyCanLackRowsWritesNoneAndKeepsWhatItsMemoryAloneHas(
      _ befell: WhileARowIsInAMemoryAlone
    ) async throws {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        let db = try await freshDatabase(folder)
        let backup = folder.appending(path: "old").path
        try await db.writeCopy(to: backup)
        try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
        try await db.emptyWriteAheadLog()

        try await withReadersHeld(db.readerCount - 1, of: db) {
          let row: SQL = "SELECT \"x\" FROM \"t\""
          #expect(try await db.readToRescueRows { tx in try tx.values(row) as [Int] } == [7])
          let (program, check) = (Program(), DamageThatACheckFound())
          switch befell {
          case .logLost, .allMovedAwaySince:
            for end in ["-wal", "-shm"] {
              try FileManager.default.removeItem(atPath: path + end)
            }
            let deleted = try await shell(
              "sqlite3 test.db 'DELETE FROM \"t\" WHERE \"x\" = 7; PRAGMA wal_checkpoint(TRUNCATE)'",
              in: folder)
            #expect(!deleted.contains("rror"), "sqlite3 printed \(deleted)")
            if befell == .allMovedAwaySince {
              _ = try await db.lostFiles()
              for end in ["", "-wal", "-shm"]
              where FileManager.default.fileExists(atPath: path + end) {
                try FileManager.default.moveItem(
                  atPath: path + end, toPath: path + ".moved" + end)
              }
            }
          case .replaced: try #require(unsafe rename(backup, path) == 0)
          case .emptied: try #require(unsafe truncate(path, 0) == 0)
          }
          #expect(
            try await program.saveIfAFileIsLost(
              from: db, remembering: check, into: saved.path))
          #expect(try await db.readToRescueRows { tx in try tx.values(row) as [Int] } == [7])
          #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [])
          let did = await program.seen.did
          try #require(did.count == 2)
          #expect(did[0] == "stopped the work")
          #expect(did[1].contains("No copy was written"), "it told: \(did[1])")
        }
        await db.closeGivingUpLostFiles()
      }
    }

    /// The file was written over by an older copy, with bytes of no database after it, and then all three were deleted, so that the
    /// answer of `db.lostFiles()` is one after which a copy has every row. The write that is under way meets the damage. A copy would be
    /// written with no error, say `ok` of itself, and lack the row 7, which then is in no memory any more either.
    @Test func noCopyIsWrittenWhereACallThatIsWaitedForMeetsADamagedFile() async throws {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        let first = try await freshDatabase(folder)
        try await first.write { tx in
          try tx.execute(
            "CREATE TABLE \"far\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL)")
        }
        let backup = folder.appending(path: "old")
        try await first.writeCopy(to: backup.path)
        try await first.write { tx in
          try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)")
          for _ in 1...100 {
            try tx.execute(
              "INSERT INTO \"far\" (\"note\") VALUES (\(String(repeating: "n", count: 3500)))")
          }
        }
        try await first.closeWithEveryFileThere()
        let db = try SQLiteDatabase(path: path, file: .mustExist)
        let far: @Sendable (Int) -> SQL = { id in
          "SELECT length(\"note\") FROM \"far\" WHERE \"id\" = \(id)"
        }
        try await db.write { tx in _ = try tx.values(far(1)) as [Int] }

        try await withReadersHeld(db.readerCount - 1, of: db) {
          let row: SQL = "SELECT \"x\" FROM \"t\""
          #expect(try await db.read { tx in try tx.values(row) as [Int] } == [7])
          let file = try FileHandle(forWritingTo: URL(filePath: path))
          let length = Int(try file.seekToEnd())
          try file.seek(toOffset: 0)
          let old = try Data(contentsOf: backup)
          try file.write(contentsOf: old + Data(repeating: 0xff, count: length - old.count))
          try file.close()
          for end in ["", "-wal", "-shm"] {
            try FileManager.default.removeItem(atPath: path + end)
          }
          let check = DamageThatACheckFound()
          var program = Program()
          program.underWay = {
            await #expect(throws: SQLiteError.self) {
              try await db.readToRescueRowsByTheWriter { tx in _ = try tx.values(far(100)) as [Int]
              }
            }
          }
          _ = try await db.lostFiles()
          #expect(db.lossMet?.aCopyCanLackRows == false)
          #expect(db.damageMet == nil)
          #expect(
            try await program.saveIfAFileIsLost(
              from: db, remembering: check, into: saved.path))
          #expect(db.damageMet != nil)
          let did = await program.seen.did
          try #require(did.count == 2)
          for words in ["malformed", "nothing is at", "No copy was written"] {
            #expect(did[1].contains(words), "it told: \(did[1])")
          }
          #expect(try await db.readToRescueRows { tx in try tx.values(row) as [Int] } == [7])
          #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [])
        }
        await db.closeGivingUpLostFiles()
      }
    }

    /// What becomes of the files, or of the call itself, while the work that is under way is waited for.
    enum DuringTheWait: String, CaseIterable, CustomTestStringConvertible {
      case aWriteSawTheLogLostFirst =
        "a write was told that the log is lost and the file is not, and then the file was moved away again"
      case anotherFileCame = "another file came to the path"
      case theOtherFileWent = "the other file that was at the path was moved away"
      case theFileCameBack = "the file was moved back, and could have been written to elsewhere"
      case cancelled = "the call was cancelled"
      var testDescription: String { rawValue }
    }

    /// In each a copy counts as one that has every row by the answer before the wait, by the one after it, or by both.
    @Test(arguments: DuringTheWait.allCases)
    func noCopyIsWrittenWhereOneCanLackRowsByWhatCameDuringTheWait(_ came: DuringTheWait)
      async throws
    {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        let db = try await freshDatabase(folder)
        let isTheFileMovedAlone = [.aWriteSawTheLogLostFirst, .theFileCameBack].contains(came)
        for end in isTheFileMovedAlone ? [""] : ["", "-wal", "-shm"] {
          try FileManager.default.moveItem(atPath: path + end, toPath: path + ".moved" + end)
        }
        if came == .theOtherFileWent { try Data("another".utf8).write(to: URL(filePath: path)) }
        let check = DamageThatACheckFound()
        var program = Program()
        program.underWay = {
          do {
            switch came {
            case .aWriteSawTheLogLostFirst:
              try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
              try FileManager.default.removeItem(atPath: path + "-wal")
              _ = try await db.readToRescueRowsByTheWriter { tx in try tx.lostFiles() }
              try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
            case .anotherFileCame: try Data("another".utf8).write(to: URL(filePath: path))
            case .theOtherFileWent: try FileManager.default.removeItem(atPath: path)
            case .theFileCameBack:
              try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
            case .cancelled: unsafe withUnsafeCurrentTask { task in unsafe task?.cancel() }
            }
          } catch { Issue.record("what was to come during the wait failed with \(error)") }
        }
        let isDone = try await Task { [program] in
          try await program.saveIfAFileIsLost(from: db, remembering: check, into: saved.path)
        }.value
        #expect(isDone)
        #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [])
        let did = await program.seen.did
        try #require(did.count == 2, "it did: \(did)")
        #expect(did[1].contains("No copy was written"), "it told: \(did[1])")
        await db.closeGivingUpLostFiles()
      }
    }

    /// The program's own work goes on until the next call, which stops it, and it asks no error of a call what it is of.
    @Test func damageWithNoFileLostStopsTheWorkAndHasNoCopyWritten() async throws {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        try await freshDatabase(folder).closeWithEveryFileThere()
        let db = try SQLiteDatabase(path: path, file: .mustExist)
        let file = try FileHandle(forWritingTo: URL(filePath: path))
        try file.seek(toOffset: 4096)
        try file.write(contentsOf: Data(repeating: 0xff, count: 4096))
        try file.close()
        let (program, check) = (Program(), DamageThatACheckFound())
        #expect(
          try await !program.saveIfAFileIsLost(from: db, remembering: check, into: saved.path))
        await #expect(throws: SQLiteError.self) { try await rowCountOfT(in: db) }
        #expect(
          try await program.saveIfAFileIsLost(from: db, remembering: check, into: saved.path))
        #expect(try await db.lostFiles() == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: saved.path) == [])
        let did = await program.seen.did
        try #require(did.count == 2)
        #expect(did[0] == "stopped the work")
        for words in ["malformed", "No copy was written"] {
          #expect(did[1].contains(words), "it told: \(did[1])")
        }
        await db.closeGivingUpLostFiles()
      }
    }

    /// The code 267 is an error of which `isOfDamagedFiles` is true and `db.damageMet` says nothing: a write mends the index.
    @Test func aFullTextIndexThatDoesNotFitItsTableStopsNoWork() async throws {
      try await withScratch { folder in
        let (db, program) = (try await freshDatabase(folder), Program())
        try await db.write { tx in
          try tx.execute(
            "CREATE TABLE \"n\" (\"id\" INTEGER PRIMARY KEY, \"body\" TEXT NOT NULL) STRICT")
          try tx.execute("INSERT INTO \"n\" (\"body\") VALUES ('first'), ('second')")
          try tx.execute(
            "CREATE VIRTUAL TABLE \"f\" USING fts5(\"body\", content='n', content_rowid='id')")
          try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
          try tx.execute("DELETE FROM \"n\" WHERE \"id\" = 1")
        }
        let question: SQL = "INSERT INTO \"f\" (\"f\", \"rank\") VALUES ('integrity-check', 1)"
        let thrown = await #expect(throws: SQLiteError.self) {
          try await db.write { tx in try tx.execute(question) }
        }
        guard case .failed(let failure)? = thrown else {
          Issue.record(
            "db.write of fts5's 'integrity-check' threw \(String(describing: thrown)), wanted SQLiteError.failed with the code 267"
          )
          return
        }
        #expect(failure.extendedCode == 267)
        #expect(failure.isOfDamagedFiles)
        #expect(db.damageMet == nil)
        let goesOn = try await !program.saveIfAFileIsLost(
          from: db, remembering: DamageThatACheckFound(), into: folder.path)
        #expect(goesOn)
        #expect(await program.seen.did == [])
        try await db.write { tx in
          try tx.execute("INSERT INTO \"f\" (\"f\") VALUES ('rebuild')")
          try tx.execute(question)
        }
        #expect(await db.close() == .closed)
      }
    }

    /// What befell the files of a program that is then told to end.
    enum BeforeTheEnd: String, CaseIterable, Codable, CustomTestStringConvertible {
      case emptied = "the file was emptied"
      case writtenOver = "an older copy was written over the file"
      case writtenOverWithNoTime =
        "an older copy was written over the file, and no time is left for the reads"
      case writtenOverWithSmallPages =
        "an older copy was written over the file, whose pages have 512 bytes"
      case writtenOverByAShorterText =
        "an older copy, in which the long text is a short one, was written over the file"
      case replaced = "another file was moved to the path, and another program looked at it"
      case indexLost =
        "the -shm file was deleted, and another program opened the path and wrote into the log"
      case indexThenFileLost =
        "the -shm file was deleted, another program wrote into the log, and the file was moved away"
      case logLostThenFileMoved =
        "the log and the -shm file were deleted, another program deleted a row in the file, and all was moved away"
      case logReplacedThenFileMoved =
        "between two looks the log and the -shm file were deleted, another program deleted a row in the file, and the file was moved away"
      case movedAwayAndBackAndAway =
        "the file was moved away, another program deleted a row in it there, it was back for a look, and was moved away again"
      case deleted = "the file, the log and the -shm file were deleted"
      case damagedThenDeleted =
        "a read met a damaged file, and then the file, the log and the -shm file were deleted"
      case closed = "the program's database was closed, and no more can be asked"
      var testDescription: String { rawValue }

      var isACopyWritten: Bool {
        ![
          .emptied, .writtenOverByAShorterText, .indexLost, .indexThenFileLost, .damagedThenDeleted,
          .closed,
        ]
        .contains(self)
      }
      /// By `db.damageMet` or a look for a lost file, before a read of the end's own meets the older copy.
      var isSeenByTheEnd: Bool {
        ![
          .writtenOver, .writtenOverWithNoTime, .writtenOverWithSmallPages,
          .writtenOverByAShorterText, .closed,
        ].contains(self)
      }
      /// Of a text in the table `long`: past the bytes that a row has in one page.
      var lengthOfTheLongText: Int { self == .writtenOverWithSmallPages ? 700 : 20000 }
      /// The text in the place of the long one in the backup.
      var textInTheBackup: String {
        self == .writtenOverByAShorterText
          ? "draft" : String(repeating: "a", count: lengthOfTheLongText)
      }
    }

    private static func rowOfT(_ x: Int) -> String {
      "SELECT 'INSERT INTO \"t\" (\"x\") VALUES (' || \"x\" || ');' FROM \"t\" WHERE \"x\" = \(x)"
    }
    private static func longRow(_ id: Int) -> String {
      "SELECT 'INSERT INTO \"long\" VALUES (\(id), CAST(X''' || hex(\"note\") || ''' AS TEXT));' FROM \"long\" WHERE \"id\" = \(id)"
    }

    private static func contents(at path: String) -> [Data?] {
      ["", "-wal"].map { FileManager.default.contents(atPath: path + $0) }
    }

    /// By README's `end(_:remembering:rows:within:into:)`, in a process of its own. The rows 1 to 3 are in a backup, the row
    /// 7 in the memory of the program alone where the file was emptied or written over, and the row 8 in the log. No close comes: the
    /// file and the log at the path are byte for byte what they were as the program was told to end.
    @Test(arguments: BeforeTheEnd.allCases)
    func aProgramThatIsToldToEndGivesItsRowsAndLeavesTheFilesAtThePathAsTheyWere(
      _ befell: BeforeTheEnd
    ) async throws {
      try await withScratch { folder in
        let (path, saved) = (
          folder.appending(path: "test.db").path, folder.appending(path: "saved")
        )
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        await #expect(processExitsWith: .exitCode(75)) {
          [folder = folder as URL, befell = befell as BeforeTheEnd] in
          let path = folder.appending(path: "test.db").path
          if befell == .writtenOverWithSmallPages {
            let made = try await shell(
              "sqlite3 test.db 'PRAGMA page_size = 512; PRAGMA journal_mode = WAL; CREATE TABLE \"made\" (\"x\")'",
              in: folder)
            try #require(made == "wal\n", "sqlite3 printed \(made)")
          }
          let db = try SQLiteDatabase(path: path, file: .madeIfMissing)
          try await db.write { tx in
            try tx.execute("CREATE TABLE \"t\" (\"x\" INTEGER PRIMARY KEY) STRICT")
          }
          try await db.write { tx in
            for x in 1...3 { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (\(x))") }
          }
          try await db.write { tx in
            try tx.execute(
              "CREATE TABLE \"long\" (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL) STRICT")
            try tx.execute("INSERT INTO \"long\" VALUES (1, \(befell.textInTheBackup))")
          }
          let backup = folder.appending(path: "backup.db").path
          try await db.writeCopy(to: backup)
          try await db.write { tx in try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (7)") }
          try await db.write { tx in
            try tx.execute(
              "UPDATE \"long\" SET \"note\" = \(String(repeating: "b", count: befell.lengthOfTheLongText))"
            )
            if befell == .writtenOverByAShorterText {
              try tx.execute(
                "INSERT INTO \"long\" VALUES (2, \(String(repeating: "c", count: befell.lengthOfTheLongText)))"
              )
            }
          }
          try await db.emptyWriteAheadLog()
          try await db.write { tx in
            _ = try tx.rows("SELECT \"x\" FROM \"t\"")
            _ = try tx.rows("SELECT \"note\" FROM \"long\"")
            try tx.execute("CREATE TABLE \"later\" (\"y\" INTEGER PRIMARY KEY) STRICT")
            try tx.execute("INSERT INTO \"later\" (\"y\") VALUES (8)")
          }
          let program = Program(told: folder.appending(path: "told"))
          switch befell {
          case .emptied: try #require(unsafe truncate(path, 0) == 0)
          case .writtenOver, .writtenOverWithNoTime, .writtenOverWithSmallPages,
            .writtenOverByAShorterText:
            let file = try FileHandle(forWritingTo: URL(filePath: path))
            // as `cp` does: what is past the end of the shorter copy is gone too
            if befell == .writtenOverByAShorterText { try file.truncate(atOffset: 0) }
            try file.write(contentsOf: Data(contentsOf: URL(filePath: backup)))
            try file.close()
          case .replaced:
            try #require(unsafe rename(backup, path) == 0)
            // the checkpoint and the deletion are what an sqlite3 up to 3.46 at the least does by itself at its end
            let seen = try await shell(
              "sqlite3 test.db .tables 'PRAGMA wal_checkpoint' && rm test.db-wal test.db-shm",
              in: folder)
            #expect(seen.contains("later"), "sqlite3 printed \(seen)")
          case .indexLost, .indexThenFileLost:
            try FileManager.default.removeItem(atPath: path + "-shm")
            let wrote = try await shell(
              "sqlite3 test.db 'PRAGMA wal_checkpoint(RESTART); CREATE TABLE \"others\" (\"y\"); INSERT INTO \"others\" VALUES (randomblob(200000))'",
              in: folder)
            #expect(!wrote.contains("rror"), "sqlite3 printed \(wrote)")
            if befell == .indexThenFileLost {
              try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
            }
          case .logLostThenFileMoved, .logReplacedThenFileMoved:
            for end in ["-wal", "-shm"] {
              try FileManager.default.removeItem(atPath: path + end)
            }
            if befell == .logLostThenFileMoved {
              // the look of each second
              _ = try await db.lostFiles()
            }
            let wrote = try await shell(
              "sqlite3 test.db 'DELETE FROM \"t\" WHERE \"x\" = 7; PRAGMA wal_checkpoint(TRUNCATE)'",
              in: folder)
            #expect(!wrote.contains("rror"), "sqlite3 printed \(wrote)")
            // where all three are away no later look shows that another program made two of them
            for end in befell == .logLostThenFileMoved ? ["", "-wal", "-shm"] : [""] {
              let file = path + end
              if FileManager.default.fileExists(atPath: file) {
                try FileManager.default.moveItem(atPath: file, toPath: file + ".moved")
              }
            }
          case .movedAwayAndBackAndAway:
            try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
            #expect(try await db.lostFiles().map(\.loss) == [.missing])
            let wrote = try await shell(
              "sqlite3 test.db.moved 'DELETE FROM \"t\" WHERE \"x\" = 7; PRAGMA wal_checkpoint(TRUNCATE)' && rm -f test.db.moved-wal test.db.moved-shm",
              in: folder)
            #expect(!wrote.contains("rror"), "sqlite3 printed \(wrote)")
            try FileManager.default.moveItem(atPath: path + ".moved", toPath: path)
            #expect(try await db.lostFiles() == [])
            try FileManager.default.moveItem(atPath: path, toPath: path + ".moved")
          case .deleted, .damagedThenDeleted:
            if befell == .damagedThenDeleted {
              // the first page is in the log too
              let file = try FileHandle(forWritingTo: URL(filePath: path))
              let length = Int(try file.seekToEnd())
              try file.seek(toOffset: 0)
              try file.write(contentsOf: Data(repeating: 0xff, count: length))
              try file.close()
              await #expect(throws: SQLiteError.self) { try await rowCountOfT(in: db) }
            }
            for end in ["", "-wal", "-shm"] {
              try FileManager.default.removeItem(atPath: path + end)
            }
          case .closed: try await db.closeWithEveryFileThere()
          }
          for end in ["", "-wal"]
          where FileManager.default.fileExists(atPath: path + end) {
            try FileManager.default.copyItem(
              atPath: path + end, toPath: folder.appending(path: "then" + end).path)
          }
          let rows =
            [
              "SELECT 'INSERT INTO \"later\" (\"y\") VALUES (' || \"y\" || ');' FROM \"later\" WHERE \"y\" = 8"
            ]
            + [7, 6, 5, 4, 3, 2, 1].map(Self.rowOfT)
            + (befell == .writtenOverByAShorterText ? [1, 2] : [1]).map(Self.longRow)
          await program.end(
            db, remembering: DamageThatACheckFound(), rows: rows,
            within: befell == .writtenOverWithNoTime ? .zero : .seconds(patienceInSeconds),
            into: ["missing", "saved"].map { folder.appending(path: $0).path })
        }
        #expect(Self.contents(at: path) == Self.contents(at: folder.appending(path: "then").path))
        let files = FileManager.default
        let names = try files.contentsOfDirectory(atPath: saved.path).sorted()
        let mark = try #require(names.first { $0.hasPrefix("do-not-open-") })
        let begin = String(mark.dropFirst("do-not-open-".count))
        #expect(
          try String(contentsOf: saved.appending(path: mark), encoding: .utf8) == begin + "\n")
        // a file that was deleted is whole here, and so is its copy, so no row is read beside that
        let ofTheRows =
          befell == .deleted
          ? []
          : ["definitions", "last", "readers", "writer"]
            .map { "\(begin)-\($0).sql" }
        let copy = "\(begin).db"
        try #require(
          names == [mark] + ofTheRows + (befell.isACopyWritten ? [copy] : []))
        if befell != .deleted {
          let given = try String(
            contentsOf: saved.appending(path: "\(begin)-writer.sql"), encoding: .utf8)
          let inserts = given.split(separator: "\n").filter {
            $0.hasPrefix("INSERT") && !$0.hasPrefix("INSERT INTO \"long\"")
          }
          if befell == .closed {
            #expect(inserts == [])
          } else if befell == .writtenOverWithNoTime {
            #expect(inserts == [])
            #expect(
              given.contains("-- the time was over: the last 9 statements were not asked here"))
          } else {
            #expect(
              // the row 7 is in the program's own file still where another took its place
              inserts
                == ["INSERT INTO \"later\" (\"y\") VALUES (8);"]
                + [7, 3, 2, 1].map { "INSERT INTO \"t\" (\"x\") VALUES (\($0));" })
            let last = try String(
              contentsOf: saved.appending(path: "\(begin)-last.sql"), encoding: .utf8)
            #expect(
              last.contains("X'\(String(repeating: "62", count: befell.lengthOfTheLongText))'"),
              "the long text as the program wrote it last, of which other reads give what was written over it"
            )
            if befell == .writtenOverByAShorterText {
              #expect(
                try String(
                  contentsOf: saved.appending(path: "\(begin)-readers.sql"), encoding: .utf8
                ).contains("X'6472616674'"), "the older text, which is short, as a reader gives it")
              #expect(
                last.split(separator: "\n").filter { $0.hasPrefix("-- SELECT") }
                  == [Self.longRow(2), Self.longRow(1)].map { "-- \($0)" }
                  + [6, 5, 4].map { "-- \(Self.rowOfT($0))" },
                "first what no reader gave whole, and last what the writer said is no row")
            }
          }
        }
        let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
          .split(separator: "\n")
        #expect(told.first?.hasPrefix("This program was told to end") == true, "it told: \(told)")
        #expect(
          told.first?.contains("could not be written into [\"\(folder.path)/missing\"]") == true)
        let next = told.dropFirst().map {
          $0.split(separator: " ").prefix(3).joined(separator: " ")
        }
        // the copy after the last read, as it can cost rows that one reader alone has in its memory, but of a file that was deleted
        let ofTheCopy =
          befell.isACopyWritten ? ["No copy to", "A copy is"] : ["No copy to", "No copy to"]
        #expect(
          next
            == (befell == .closed ? ["Which files are"] : [])
              + (befell.isSeenByTheEnd ? ["Until its end"] : [])
              + (befell == .deleted ? [] : [befell == .closed ? "Not all rows" : "The rows that"])
              + ofTheCopy,
          "it told: \(told)")
        if !befell.isACopyWritten { return }
        let copied = try SQLiteDatabase(path: saved.appending(path: copy).path, file: .mustExist)
        let (early, tables): ([Int], [String]) = try await copied.read { tx in
          (
            try tx.values("SELECT \"x\" FROM \"t\" ORDER BY \"x\""),
            try tx.values("SELECT \"name\" FROM \"sqlite_schema\" WHERE \"name\" = 'later'")
          )
        }
        try await copied.closeWithEveryFileThere()
        // with no error, and though the program's own reads gave each of these rows
        #expect(
          early == ([.deleted, .replaced].contains(befell) ? [1, 2, 3, 7] : [1, 2, 3]),
          "a copy of a file that was written over, or that another program wrote into, lacks the row that the program read before it"
        )
        #expect(
          tables == (befell == .replaced ? [] : ["later"]),
          "a copy lacks the table that was in the log, where another program looked at another file beside it"
        )
      }
    }

    private static func noteRow(_ table: String, _ id: Int) -> String {
      "SELECT 'INSERT INTO \"\(table)\" VALUES (' || \"id\" || ', ''' || \"note\" || ''');' FROM \"\(table)\" WHERE \"id\" = \(id)"
    }

    /// The log was cut. The connection that writes has the long text in its memory alone, and lacks the table `gone`, by a read of which
    /// SQLite ends the transaction: a disk I/O error, of the code 522. The next transaction begins by the first page, which is read
    /// again then, from what the cut has left of the log, or not at all. The long text is asked after `gone`, as its first read failed.
    @Test(arguments: [true, false])
    func theLastReadsGoOnInANewTransactionOnceAReadHasEndedTheirs(
      _ isTheFirstPageInTheLogStill: Bool
    ) async throws {
      try await withScratch { folder in
        let saved = folder.appending(path: "saved")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: false)
        await #expect(processExitsWith: .exitCode(75)) {
          [
            folder = folder as URL,
            isTheFirstPageInTheLogStill = isTheFirstPageInTheLogStill as Bool
          ] in
          let db = try await freshDatabase(folder)
          try await db.write { tx in
            for (table, length) in [("gone", 20), ("middle", 600), ("long", 20000)] {
              try tx.execute(
                "CREATE TABLE \(identifier: table) (\"id\" INTEGER PRIMARY KEY, \"note\" TEXT NOT NULL) STRICT"
              )
              try tx.execute(
                "INSERT INTO \(identifier: table) VALUES (1, \(String(repeating: "a", count: length))), (2, 'a')"
              )
            }
          }
          try await db.emptyWriteAheadLog()
          let log = folder.appending(path: "test.db-wal").path
          let first = try await shell(
            "sqlite3 test.db 'PRAGMA user_version = 1' && wc -c < test.db-wal", in: folder)
          let kept = try #require(Int(first.trimmingCharacters(in: .whitespacesAndNewlines)))
          let changed = try await shell(
            "sqlite3 test.db \"UPDATE gone SET note = 'b'; UPDATE long SET note = replace(note, 'a', 'b')\"",
            in: folder)
          try #require(changed == "", "sqlite3 printed \(changed)")
          try await db.write { tx in
            _ = try tx.rows("SELECT \"note\" FROM \"middle\"")
            _ = try tx.rows("SELECT \"note\" FROM \"long\"")
            try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (1)")
          }
          // an integer overflow, but in a transaction that has set the number to 0, as each of the last reads is in
          let longAtLast =
            Self.noteRow("long", 1)
            + " AND CASE (SELECT \"user_version\" FROM pragma_user_version) WHEN 0 THEN 1 ELSE abs(-9223372036854775808) END"
          try #require(unsafe truncate(log, off_t(isTheFirstPageInTheLogStill ? kept : 0)) == 0)
          await Program(told: folder.appending(path: "told")).end(
            db, remembering: DamageThatACheckFound(),
            rows: [
              Self.noteRow("gone", 1), Self.noteRow("gone", 2), longAtLast,
              Self.noteRow("middle", 1),
            ],
            within: .seconds(patienceInSeconds), into: [folder.appending(path: "saved").path])
        }
        let name = try #require(
          try FileManager.default.contentsOfDirectory(atPath: saved.path).first {
            $0.hasSuffix("-last.sql")
          })
        let last = try String(contentsOf: saved.appending(path: name), encoding: .utf8)
          .split(separator: "\n").filter { !$0.hasPrefix("-- SELECT") }
          .map { String($0.prefix(41)) }
        let given = [
          "INSERT INTO \"middle\" VALUES (1, 'aaaaaaaa",
          "-- the writer failed: SQLite failed (522)",
        ]
        #expect(
          last
            == (isTheFirstPageInTheLogStill
              ? given + [given[1], "INSERT INTO \"long\" VALUES (1, 'bbbbbbbbbb"]
              : given + [
                "-- the writer failed: SQLite failed (522)",
                "-- no transaction could begin: the last 2",
              ]))
        let told = try String(contentsOf: folder.appending(path: "told"), encoding: .utf8)
        #expect(told.contains("Not all rows were given") == !isTheFirstPageInTheLogStill, "\(told)")
      }
    }

    /// What a program meets in one of its two folders as it starts.
    enum BeforeAStart: String, CaseIterable, CustomTestStringConvertible {
      case nothing = "nothing"
      case oneThatCannotBeWritten = "one folder cannot be written"
      case noneThatCanBeWritten = "no folder can be written"
      case oneThatIsNotThere = "one folder is not there"
      case aMarkOfAnotherProgram = "a mark of another program is in one"
      case aMarkMadeByHand = "a mark made by hand, with nothing in it, is in one"
      var testDescription: String { rawValue }
    }

    @Test(arguments: BeforeAStart.allCases)
    func aProgramOpensTheDatabaseOnlyWhereEachFolderIsThereWithNoMarkAndOneCanBeWritten(
      _ met: BeforeAStart
    ) async throws {
      try await withScratch { folder in
        let folders = ["one", "two"].map { folder.appending(path: $0).path }
        for new in folders {
          try FileManager.default.createDirectory(
            atPath: new, withIntermediateDirectories: false)
        }
        switch met {
        case .nothing: break
        case .oneThatCannotBeWritten: try #require(unsafe chmod(folders[1], 0o500) == 0)
        case .noneThatCanBeWritten:
          for shut in folders { try #require(unsafe chmod(shut, 0o500) == 0) }
        case .oneThatIsNotThere: try FileManager.default.removeItem(atPath: folders[1])
        case .aMarkOfAnotherProgram:
          try Data("ended-1\n".utf8).write(to: URL(filePath: folders[1] + "/do-not-open-ended-1"))
        case .aMarkMadeByHand:
          try Data().write(to: URL(filePath: folders[1] + "/do-not-open"))
        }
        let program = Program()
        let mayOpen = await program.mayOpenTheDatabase(whoseEndWritesInto: folders)
        let told = await program.seen.did
        if [.oneThatCannotBeWritten, .noneThatCanBeWritten].contains(met) {
          for shut in folders { try #require(unsafe chmod(shut, 0o700) == 0) }
          guard
            permissionsBind(
              orSayNotHeld: "what a program may do at its start, and tells, where \(met.rawValue)")
          else { return }
        }
        #expect(mayOpen == [.nothing, .oneThatCannotBeWritten].contains(met), "it told: \(told)")
        #expect(told.isEmpty == (met == .nothing), "it told: \(told)")
        for new in folders where met != .oneThatIsNotThere {
          let left = try FileManager.default.contentsOfDirectory(atPath: new)
          #expect(left.allSatisfy { $0.hasPrefix("do-not-open") }, "it left \(left)")
        }
      }
    }
  #endif

  private enum BeforeAFileIsWritten: String, CaseIterable, CustomTestStringConvertible {
    case nothing = "nothing"
    case aFileIsLost = "a file is lost"
    case aFileWasLostAndIsBack = "a file was lost, as another call saw, and is back"
    case damage = "another call met damage"
    var testDescription: String { rawValue }
  }

  @Test(arguments: BeforeAFileIsWritten.allCases)
  private func aBodyWritesItsFileOnlyWhereItsWriteCanBeKept(_ met: BeforeAFileIsWritten)
    async throws
  {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        try await insertIntoT(1, in: db)
        if met == .damage { try await letSQLiteFindDamage(extendedCode: 11, in: db) }
        let path = try realPath(folder) + "/test.db"
        let page = folder.appending(path: "page.html")
        let latch = holds.latch()
        let write = holds.task {
          try await db.write { tx in
            if met != .damage { try tx.execute("INSERT INTO \"t\" (\"x\") VALUES (2)") }
            try latch.hold()
            try Program().throwIfAFileIsLostOrDamaged(of: db, askedBy: tx)
            try Data("2".utf8).write(to: page, options: .atomic)
          }
        }
        try await latch.waitEntered()
        switch met {
        case .nothing: break
        case .aFileIsLost: try FileManager.default.removeItem(atPath: path)
        case .aFileWasLostAndIsBack:
          try FileManager.default.moveItem(atPath: path, toPath: path + ".away")
          try #require(try await db.lostFiles().count == 1)
          try FileManager.default.moveItem(atPath: path + ".away", toPath: path)
        case .damage:
          let reading = try await refusal {
            try await db.read { tx in _ = try tx.rows("SELECT \"x\" FROM \"t\"") }
          }
          try #require(reading == .byDamage(.statement, code: 11))
        }
        latch.release()
        let refused = try await refusal { try await write.value }
        let wanted: RefusalOfACall =
          switch met {
          case .nothing: .none
          case .aFileIsLost, .aFileWasLostAndIsBack: .byALoss(.commit)
          case .damage: .byDamage(.commit, code: 11)
          }
        #expect(refused == wanted)
        #expect(FileManager.default.fileExists(atPath: page.path) == (met == .nothing))
        await db.closeGivingUpLostFiles()
      }
    }
  }

  private static func notKnown(_ begun: Int) -> String {
    "-- not all readers are known to be asked: \(begun) of 4 began a read, "
  }

  @Test(arguments: [
    "/// Called until it returns true", "/// What the readers of `db` give",
    "/// Asked before each open of the database", "/// The first line by which a check",
    "/// What a person was shown of the losses",
    "/// What a check says of the whole file", "/// The way of a program from a SIGTERM",
    "/// The `within` of `end`", "/// The way out where `db.close()` met",
    "/// Copies each file that was deleted",
    "/// The one way out of a program", "/// Called in a body right before",
  ])
  func theProgramOfREADMEIsTheOneTestedHere(_ firstWords: String) throws {
    let readme = try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
    let tested = try function(
      in: String(contentsOfFile: #filePath, encoding: .utf8), beginningWith: firstWords)
    #expect(
      readme.contains("\n## Watch the files of an open database\n"),
      "the words of a copy that failed link to a heading of README that is gone: change adviceOnCopying in SQLiteError.swift with it"
    )
    #expect(
      try function(in: readme, beginningWith: firstWords) == tested,
      "README's program under \"Watch the files of an open database\" is not the one of this file: write there what stands here"
    )
  }
}

/// The most memory this process has had at one time, in kilobytes.
private func mostMemory() throws -> Int {
  #if os(Linux)
    // not getrusage, which counts from the program that started this one
    let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
    let line = try #require(
      status.split(separator: "\n").first { $0.hasPrefix("VmHWM:") }, "/proc/self/status: \(status)"
    )
    return try #require(line.split(separator: " ").dropFirst().first.flatMap { Int($0) }, "\(line)")
  #else
    var usage = rusage()
    try #require(unsafe getrusage(RUSAGE_SELF, &usage) == 0, "getrusage gave the error \(errno)")
    return usage.ru_maxrss / 1024
  #endif
}
