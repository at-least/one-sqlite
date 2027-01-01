/// By which `read`, `write` and `writeWithoutForeignKeys` are refused once a file of the database was lost or a call has met damage. It keeps
/// nothing: `lossMet` and `damageMet` are the one memory, so what ends them ends the refusal, and nothing else has to be set back.
struct RefusalByItsFiles: Sendable {
  let damage: DamageMet
  let losses: LossMet
  let busyTimeout: Duration
  /// The path of the database's log, for the words.
  let log: String
  /// The step that did not begin, and the one that did not end, which say in the error what was not done.
  let begin: SQLiteStep
  let end: SQLiteStep

  /// From the memory alone, with no question to the system, so it can be asked at each try of a wait: nil where nothing is known against the call.
  func beforeTheBody() -> SQLiteError? { known(at: begin) }

  /// For an error of the transaction's begin, which gives way as the body's does. `known` is what `beforeTheBody()` said as it ended the wait for a
  /// lock, and nil where it ended none: SQLite answers such a wait as one whose whole time was over, and a loss can be forgotten by now.
  func inPlaceOfTheErrorOfTheBegin(_ error: any Error, whoseWaitWasEndedBy known: SQLiteError?)
    -> any Error
  {
    namesTheDamage(error, metAt: begin) ? error : beforeTheBody() ?? known ?? error
  }

  /// What the call throws once its body has ended, or the check that a `writeWithoutForeignKeys` makes after it, by a look at the files, and nil
  /// where the transaction goes on. `error` is what that threw, and nil where it returned. An error of `step` by which it met damage stays. Every
  /// other one gives way: what was read in such a database is no answer, so neither is the error that a body made of it.
  func after(_ step: SQLiteStep, on connection: Connection, whichThrew error: (any Error)?)
    -> (any Error)?
  {
    var notAnswered: SQLiteError?
    // first, whatever is known: a loss is noted also where damage comes before it
    do throws(SQLiteError) { _ = try connection.lostFiles() } catch { notAnswered = error }
    if let error, namesTheDamage(error, metAt: step) { return error }
    return known(at: end) ?? notAnswered ?? error
  }

  /// Damage comes before a loss, as a program that meets both writes no copy at first.
  private func known(at step: SQLiteStep) -> SQLiteError? {
    damage.error(at: step, step.whatWasNotDone, busyTimeout: busyTimeout, log: log)
      ?? losses.met.map { .filesAreLost($0, step: step, log: log) }
  }

  /// Whether it is SQLite's error of this database, from `step` of a call, which met damage there. A body can throw what names no statement of
  /// its own as well: `db.damageMet`, the error of a close, or that of another database, whose files say nothing of this one's.
  private func namesTheDamage(_ error: any Error, metAt step: SQLiteStep) -> Bool {
    guard damage.extendedCode != nil, case .failed(let failure)? = error as? SQLiteError else {
      return false
    }
    return failure.step == step && failure.log.map(ExactText.init) == ExactText(log)
      && DamageMet.isOfTheFile(failure.extendedCode)
  }
}
