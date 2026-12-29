import Synchronization

/// What the looks for lost files found on a database, by any of its connections: the one place where that is kept, from the open of the database
/// to its end. A file that is back at its path takes nothing away here, as another program can have written into it while it was elsewhere. Only
/// `forget(_:unlessALossWasNotedSince:)` does.
final class LossMet: Sendable {
  private struct Noted {
    var looks: [SQLiteLookForLostFiles] = []
    /// Of the looks that named a lost file, those that are kept already too.
    var losses: UInt64 = 0
    /// How often what was kept was forgotten.
    var forgettings: UInt64 = 0
    /// Of the looks in which the system answered of each file, whether they are kept or not.
    var looksAnswered: UInt64 = 0
  }

  // one-owner: synchronous-caller: a look is made in the body of a read or a write and inside SQLite's calls, as before the log begins anew, on the thread of whichever connection it is: none of them can await an owner
  private let noted = Mutex(Noted())

  /// Nil where no look has found a loss.
  var met: SQLiteLossMet? {
    let looks = noted.withLock(\.looks)
    return looks.isEmpty ? nil : SQLiteLossMet(looks: looks)
  }

  /// How often a look found a loss, a known one too: for `forget(_:unlessALossWasNotedSince:)`.
  var lossesNoted: UInt64 { noted.withLock(\.losses) }

  /// How often the system answered a look whole, by any connection: a look that fails after one more of these fails anew.
  var looksAnswered: UInt64 { noted.withLock(\.looksAnswered) }

  /// What `ask` learned, noted here before this returns. `ask` throws nothing, so that no error passes the note: what the system did not say is a
  /// part of the look.
  ///
  /// A look that names a lost file is always noted. Any other tells something only of a loss that was remembered as it began and is still: begun
  /// before a loss, or before a person's word, it says nothing of what was noted since.
  func look(_ ask: () -> LookMade) -> LookMade {
    let forgettingsBefore = noted.withLock { $0.looks.isEmpty ? nil : $0.forgettings }
    let made = ask()
    noted.withLock {
      if made.refusal == nil { $0.looksAnswered += 1 }
      if !made.look.lost.isEmpty {
        $0.losses += 1
      } else if $0.forgettings != forgettingsBefore {
        return
      }
      if !$0.looks.contains(made.look) { $0.looks.append(made.look) }
    }
    return made
  }

  /// `judged` is what the person was shown. Nothing is forgotten where a look that names a lost file is not among those of `judged`, nor where a
  /// loss was noted since `lossesNoted` was `count`, though it is the same as a judged one and its file is back: nobody has judged that one.
  func forget(_ judged: SQLiteLossMet, unlessALossWasNotedSince count: UInt64) -> SQLiteForgetting {
    noted.withLock {
      if $0.looks.isEmpty { return .forgotten }
      // a look that came since and names no lost file is what the person has waited for, or was not answered, and no loss
      guard $0.losses == count,
        $0.looks.allSatisfy({ $0.lost.isEmpty || judged.looks.contains($0) })
      else {
        return .lossFoundMeanwhile(SQLiteLossMet(looks: $0.looks))
      }
      $0.looks = []
      $0.forgettings += 1
      return .forgotten
    }
  }
}

/// A look for lost files as a connection has made it.
struct LookMade {
  let look: SQLiteLookForLostFiles
  /// What `lostFiles()` throws, once the look is noted: nil where the system answered of each file.
  let refusal: SQLiteError?
}
