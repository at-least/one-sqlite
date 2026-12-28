import Synchronization

/// What the looks for lost files found on a database, by any of its connections: the one place where that is kept, from the open of the database
/// to its end. A file that is back at its path takes nothing away here, as another program can have written into it while it was elsewhere. Only
/// `forget(_:unlessALossWasNotedSince:)` does.
final class LossMet: Sendable {
  private struct Noted {
    var answers: [[SQLiteLostFile]] = []
    /// Of the answers that named a file, those that are kept already too.
    var losses: UInt64 = 0
  }

  // one-owner: synchronous-caller: a look is made in the body of a read or a write and inside SQLite's calls, as before the log begins anew, on the thread of whichever connection it is: none of them can await an owner
  private let noted = Mutex(Noted())

  /// Nil where no look has found a loss.
  var met: SQLiteLossMet? {
    let answers = noted.withLock(\.answers)
    return answers.isEmpty ? nil : SQLiteLossMet(answers: answers)
  }

  /// How often a look found a loss, a known one too: for `forget(_:unlessALossWasNotedSince:)`.
  var lossesNoted: UInt64 { noted.withLock(\.losses) }

  /// What `ask` finds, noted here before this returns.
  func look(_ ask: () throws(SQLiteError) -> [SQLiteLostFile]) throws(SQLiteError)
    -> [SQLiteLostFile]
  {
    // before the question: a loss that another look notes while this one asks is no file that came back
    let wasOneLost = noted.withLock { !$0.answers.isEmpty }
    let found = try ask()
    if !found.isEmpty || wasOneLost { note(found) }
    return found
  }

  private func note(_ found: [SQLiteLostFile]) {
    noted.withLock {
      if !found.isEmpty { $0.losses += 1 }
      // an empty answer after `forget` is one of a database that never lost a file
      if found.isEmpty, $0.answers.isEmpty { return }
      if !$0.answers.contains(found) { $0.answers.append(found) }
    }
  }

  /// `judged` is what the person was shown. Nothing is forgotten where an answer that names a file is not among those of `judged`, nor where a
  /// loss was noted since `lossesNoted` was `count`, though it is the same as a judged one and its file is back: nobody has judged that one.
  func forget(_ judged: SQLiteLossMet, unlessALossWasNotedSince count: UInt64) -> SQLiteForgetting {
    noted.withLock {
      if $0.answers.isEmpty { return .forgotten }
      // an empty answer that came since is what the person has waited for, and no loss
      guard $0.losses == count,
        $0.answers.allSatisfy({ $0.isEmpty || judged.answers.contains($0) })
      else {
        return .lossFoundMeanwhile(SQLiteLossMet(answers: $0.answers))
      }
      $0.answers = []
      return .forgotten
    }
  }
}
