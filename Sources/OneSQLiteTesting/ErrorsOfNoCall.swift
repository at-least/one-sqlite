public import OneSQLite

/// The call of the program, or the part of one, that an error of `errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:)` is of.
public enum SQLiteFailingCall: Hashable, Sendable {
  /// A statement inside a body, with its text.
  case statement(String)
  /// The start of a `read`, before its body.
  case beginRead
  /// The end of a `read`, after its body: the refusal by damage that a call on the database has met.
  case endRead
  /// The start of a `write`, before its body.
  case beginWrite
  /// The end of a `write`, after its body.
  case commit
  /// The check of every foreign key at the end of a `writeWithoutForeignKeys`.
  case foreignKeyCheck
  case vacuum
  /// The second part of `vacuum()`, after the rebuild was committed.
  case vacuumCheckpoint
  case emptyWriteAheadLog
  case lostFiles
  case writeCopy(to: String)
  /// `db.close()`, which throws nothing: the error in its answer `SQLiteClose.stillOpenAsAFileIsDamaged`.
  case close
}

/// The codes of SQLite, each with the number of its extended ones: 10 has 266, which is 10 | 1 << 8, and so on. `ErrorsOfNoCallTests` holds
/// the numbers against SQLite's own list.
package let extendedCodesOfSQLite: [Int32: Int32] = [
  1: 6, 5: 3, 6: 2, 7: 0, 8: 6, 10: 36, 11: 3, 13: 0, 14: 6, 15: 0, 18: 0, 19: 12, 20: 0,
  21: 0, 26: 0,
]

/// What a file, its disk, its locks and the memory give, at whichever statement.
private let codesOfTheFile: Set<Int32> = [7, 8, 10, 11, 13, 14, 26]

extension SQLiteFailingCall {
  fileprivate var step: SQLiteStep {
    switch self {
    case .statement: .statement
    case .beginRead: .beginRead
    case .endRead: .endRead
    case .beginWrite: .beginWrite
    case .commit: .commit
    case .foreignKeyCheck: .foreignKeyCheck
    case .vacuum: .vacuum
    case .vacuumCheckpoint: .vacuumCheckpoint
    case .emptyWriteAheadLog: .emptyWriteAheadLog
    case .lostFiles: .lostFiles
    case .writeCopy: .writeCopy
    case .close: .close
    }
  }

  /// Those that such a call can throw. Left out are those by which the package or SQLite throws no error there: a code that this
  /// table lacks and a call threw all the same is a fault of the table.
  fileprivate var codes: Set<Int32> {
    switch self {
    case .statement: codesOfTheFile.union([1, 5, 6, 15, 18, 19, 20])
    case .beginRead, .beginWrite, .emptyWriteAheadLog: codesOfTheFile.union([5, 15])
    case .commit: codesOfTheFile.union([19])
    case .vacuum: codesOfTheFile.union([1, 5, 15])
    case .foreignKeyCheck: codesOfTheFile.union([1])
    case .vacuumCheckpoint: codesOfTheFile
    case .lostFiles: [10]
    // 21 of a path that is not taken
    case .writeCopy: codesOfTheFile.union([1, 5, 15, 21])
    case .endRead, .close: [10, 11, 26]
    }
  }
}

/// For a test of what a program does by an error of a call on an open database: the error that such a call throws with this code of SQLite's,
/// in the case, with the values and with the words that it has then. No call failed, and `path` is that of a database which need not be there.
///
/// `extendedCode` is the whole code, as `SQLiteFailure.extendedCode` reads it: 11 for a damaged file, 26 for one that is no database, 522 for a
/// page that is gone, 13 for a full disk, 5 for the lock of another connection, 787 for a foreign key. `message` is the words that SQLite has for
/// the code where it is left out, which for a statement often are others, as those that name the constraint. `busyTimeout` is the wait of the
/// database's open, which the error has with the code 5.
///
/// Of a `.writeCopy(to:)` 1290 gives the error whose `SQLiteFailure.copyIsThereAlthoughTheCallThrew` is true: the copy stays, and its folder could
/// not be synced. 14 is of a folder that is not there, 21 of a path where something is already, 522 of a database's file that was cut, and 13 of a
/// full disk. No file is made or looked for at the path of the copy.
///
/// Throws `SQLiteTestingError` where no such call throws the code. Every other case of `SQLiteError` a test makes by itself, as each value in it is
/// public. The error of a call for a lost file is one of these, `SQLiteError.filesAreLost`.
///
/// No database meets anything by it, so `db.damageMet` stays nil: `letSQLiteFindDamage(extendedCode:in:)` brings an open database there.
public func errorOfACall(
  _ call: SQLiteFailingCall, extendedCode: Int32, message: String? = nil,
  busyTimeout: Duration = .seconds(10), onDatabaseAt path: String
) throws(SQLiteTestingError) -> SQLiteError {
  let name = "errorOfACall(_:extendedCode:message:busyTimeout:onDatabaseAt:)"
  try refuse(extendedCode, byWhich: "a call of `\(call.step)`", among: call.codes, in: name)
  // of a key that is deferred, which alone waits for the commit
  if call == .commit, extendedCode & 0xff == 19, extendedCode != 787 {
    throw SQLiteTestingError(
      description:
        "\(name) was asked for a commit that is refused with the code \(extendedCode), and SQLite refuses one for a foreign key alone: give 787, or give the statement that met the other constraint as .statement(sql)"
    )
  }
  if [.endRead, .close].contains(call), !DamageMet.isOfTheFile(extendedCode) {
    throw SQLiteTestingError(
      description:
        "\(name) was asked for `\(call.step)` with the code \(extendedCode), and the package's own refusal there names damage of the file alone: give 11, 26 or 522"
    )
  }
  let (sql, copy): (String, String?) =
    switch call {
    case .statement(let sql): (sql, nil)
    case .writeCopy(let copy): ("", copy)
    default: ("", nil)
    }
  return .ofNoCall(
    extendedCode, message: message, at: call.step, sql: sql, copy: copy, busyTimeout: busyTimeout,
    log: try log(ofDatabaseAt: path, for: name))
}

/// For a test of what a program does by an open that SQLite refused: the `SQLiteError.cannotOpen` with this code, with the values and the words that
/// it has then. No open failed, and nothing is looked for at `path`.
///
/// `extendedCode` and `message` are as those of `errorOfACall`: 5 for a lock, 11 for a damaged file, 522 where the log of a running program is
/// lost, 14 where the file or its folder may not be opened. `SQLiteError.openAgain` has each of its three answers among these.
///
/// Throws `SQLiteTestingError` where no open is refused with the code. 21 is that of the package's own refusals, which a test brings about by a
/// path: `:memory:` or a folder for one that is merely wrong.
public func errorOfAnOpen(
  extendedCode: Int32, message: String? = nil, busyTimeout: Duration = .seconds(10),
  ofDatabaseAt path: String
) throws(SQLiteTestingError) -> SQLiteError {
  let name = "errorOfAnOpen(extendedCode:message:busyTimeout:ofDatabaseAt:)"
  try refuse(extendedCode, byWhich: "an open", among: codesOfAnOpen, in: name)
  return .ofNoOpen(
    path, extendedCode, message: message, busyTimeout: busyTimeout,
    log: try log(ofDatabaseAt: path, for: name))
}

private let codesOfAnOpen = codesOfTheFile.union([1, 5, 15])

/// What an open saw happen to the files of the database, for `errorOfAnOpen(whoseFilesChanged:besides:busyTimeout:ofDatabaseAt:)`.
public enum SQLiteChangeDuringAnOpen: Hashable, Sendable {
  /// The database's own file was moved or deleted, and nothing is at its path. The error's `lostLog` is nil.
  case fileIsGone
  /// The log beside it was deleted, and another is at its path, as the open makes one there. This became of the writes in the one from before,
  /// which `lostLog` says.
  case logIsLost(SQLiteLostLog.Writes)
  /// The `-shm` file alone was deleted, which holds no row: `writesCanBeLost` of the error's `filesChangedDuringTheOpen` is false.
  case sharedMemoryIsGone
}

/// The same of an open that saw the files change under it, whose `SQLiteFailure.filesChangedDuringTheOpen` names the one that did. `besides` is the code of
/// what else refused it, as 5 for a lock, and nil where the change alone did. `losing(_:duringTheOpenOf:)` has a real open lose its log.
///
/// Throws `SQLiteTestingError` where no open is refused with the code, for a lost log beside the codes 11 and 26, as such an open is refused
/// for the log alone, and what it read in the file is in `SQLiteLostLog.Writes.notCopied`, and for a lost `-shm` file beside any code: an open looks
/// at that file last, and one that something else refused before has not looked at it.
public func errorOfAnOpen(
  whoseFilesChanged change: SQLiteChangeDuringAnOpen, besides extendedCode: Int32? = nil,
  busyTimeout: Duration = .seconds(10), ofDatabaseAt path: String
) throws(SQLiteTestingError) -> SQLiteError {
  let name = "errorOfAnOpen(whoseFilesChanged:besides:busyTimeout:ofDatabaseAt:)"
  let log = try log(ofDatabaseAt: path, for: name)
  let writes: SQLiteLostLog.Writes? =
    if case .logIsLost(let writes) = change { writes } else { nil }
  if let extendedCode {
    try refuse(extendedCode, byWhich: "an open", among: codesOfAnOpen, in: name)
    if change == .sharedMemoryIsGone {
      throw SQLiteTestingError(
        description:
          "\(name) was asked for a lost -shm file beside the code \(extendedCode), and an open that something else refused has not looked at that file: leave besides out, or call errorOfAnOpen(extendedCode: \(extendedCode), ofDatabaseAt: …)"
      )
    }
    if writes != nil, [11, 26].contains(extendedCode & 0xff) {
      throw SQLiteTestingError(
        description:
          "\(name) was asked for a lost log beside the code \(extendedCode), and an open that lost its log is refused for that alone: leave besides out, and give .logIsLost(.notCopied(code: \(extendedCode), message: …))"
      )
    }
  }
  let file = String(log.dropLast("-wal".count))
  let lost =
    switch change {
    case .fileIsGone: SQLiteLostFile(.database, path: file, loss: .missing)
    case .logIsLost: SQLiteLostFile(.log, path: log, loss: .replaced)
    case .sharedMemoryIsGone: SQLiteLostFile(.sharedMemory, path: file + "-shm", loss: .missing)
    }
  return .ofNoOpen(
    path, thatLost: lost, writes: writes, besides: extendedCode, busyTimeout: busyTimeout, log: log)
}

private func refuse(
  _ extendedCode: Int32, byWhich call: String, among codes: Set<Int32>, in name: String
) throws(SQLiteTestingError) {
  let (code, kind) = (extendedCode & 0xff, extendedCode >> 8)
  guard let kinds = extendedCodesOfSQLite[code], (0...kinds).contains(kind), codes.contains(code)
  else {
    throw SQLiteTestingError(
      description:
        "\(name) was asked for \(call) with the code \(extendedCode), which none throws: give a code of https://sqlite.org/rescode.html whose last 8 bits are one of \(codes.sorted().map(String.init).joined(separator: ", ")), as SQLiteFailure.extendedCode reads it"
    )
  }
}

private func log(ofDatabaseAt path: String, for name: String) throws(SQLiteTestingError) -> String {
  FileLayer.text(of: FileLayer.path("-wal", beside: try file(ofDatabaseAt: path, for: name)))
}

/// For a test of what a program does where it cannot learn whether a file is lost: in `body`, each `db.lostFiles()` and `tx.lostFiles()` on `db`
/// throws the `SQLiteError.failed` that it throws where the system does not say what is at the path of a file or how long the database's own is,
/// with the extended code 1802. Here it is the database's own file of which nothing is known. The system is asked of the other two, and a loss of
/// one of them is found and noted in `db.lossMet` as ever, though the look throws.
///
/// Where no look has found a file lost, and no call has met a damaged one, `db.emptyWriteAheadLog()` and `db.vacuum()` throw that error too, and `db.close()`
/// returns `SQLiteClose.stillOpenAsTheLookFailed`. Where a look has, before the body or in it, `db.lossMet` is what counts: the two throw
/// `SQLiteError.filesAreLost`, the close returns `SQLiteClose.stillOpen`, and among the looks of `db.lossMet` is one with the database's own file
/// in `notAnswered`.
///
/// Each `read` and each `write` throws in `body` too, once its own body has run, and nothing that a write did is kept: that same error, or
/// `SQLiteError.filesAreLost` where a look has found a file lost, from the call after it on before its body runs. `db.readToRescueRows`,
/// `db.readToRescueRowsByTheWriter` and `db.writeCopy(to:)` go on. After `body` the database looks again, and where nothing was found lost its
/// calls go through.
///
/// It has each connection of `db` by itself before the body and after it, so it waits for the calls of `db` under way: a test that holds a read
/// or a write open meanwhile waits here for good. Throws what `body` does, and `SQLiteTestingError` before the body runs where another call of this
/// for `db` is under way.
nonisolated(nonsending) public func refusingTheLookForLostFiles<T>(
  on db: SQLiteDatabase, _ body: nonisolated(nonsending) () async throws -> T
) async throws -> T {
  guard try await db.beginRefusingTheLookForLostFiles() else {
    throw SQLiteTestingError(
      description:
        "refusingTheLookForLostFiles(on:_:) was called for a database while another call of it for that one was under way, whose end would end both: call it once around all that is to meet the refusal"
    )
  }
  let ended: Result<T, any Error>
  do { ended = .success(try await body()) } catch { ended = .failure(error) }
  await db.endRefusingTheLookForLostFiles()
  return try ended.get()
}
