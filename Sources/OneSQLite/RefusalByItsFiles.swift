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

  /// For an error of the transaction's begin, which gives way as the body's does.
  func inPlaceOfTheErrorOfTheBegin(_ error: any Error) -> any Error {
    namesTheDamage(error) ? error : beforeTheBody() ?? error
  }

  /// What the call throws as its body has ended, by the one look that it makes, and nil where the transaction goes on to its end. `error` is what
  /// the body threw, and nil where it returned. An error of the body that names a statement which met damage stays. Every other one gives way:
  /// what was read in such a database is no answer, so neither is the error that a body made of it.
  func afterTheBody(on connection: Connection, whichThrew error: (any Error)?) -> (any Error)? {
    var notAnswered: SQLiteError?
    // first, whatever is known: a loss is noted also where damage comes before it
    do throws(SQLiteError) { _ = try connection.lostFiles() } catch { notAnswered = error }
    if let error, namesTheDamage(error) { return error }
    return known(at: end) ?? notAnswered ?? error
  }

  /// Damage comes before a loss, as a program that meets both writes no copy at first.
  private func known(at step: SQLiteStep) -> SQLiteError? {
    damage.error(at: step, step.whatWasNotDone, busyTimeout: busyTimeout, log: log)
      ?? losses.met.map { .filesAreLost($0, step: step, log: log) }
  }

  /// Whether it is SQLite's error of a statement that met damage, while damage of this database is known. `db.damageMet`, which a body can throw
  /// too, names no statement of this call. One of another database is told from this one's only while no damage of this one is known, as the
  /// error does not say whose it is.
  private func namesTheDamage(_ error: any Error) -> Bool {
    guard damage.extendedCode != nil, case .failed(let failure)? = error as? SQLiteError else {
      return false
    }
    return failure.step != .damageMet && DamageMet.isOfTheFile(failure.extendedCode)
  }
}
