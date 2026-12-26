/// A file of a database that is open here, where the path no longer leads to it or it was emptied: see `db.lostFiles()`.
public struct SQLiteLostFile: Hashable, Sendable, CustomStringConvertible {
  public enum Loss: Hashable, Sendable {
    /// The file was deleted or moved, and nothing is at the path, or its folder is one that this process may not search.
    case missing
    /// The file was deleted or moved, and something else is at the path: another file, or a link, also one that leads to the very file.
    /// By such a link another program opens the file with a log and a `-shm` file beside the link's target, and the two programs
    /// write over each other's commits.
    case replaced
    /// The file is at the path, and holds nothing. Of the database's file alone: a log of no bytes is one that was emptied
    /// into the file, as `emptyWriteAheadLog()` leaves it, and a `-shm` file is not looked at for its size.
    case emptied
  }

  /// The whole path as SQLite opened it, each link in the caller's path followed: that of the database's file, of its log,
  /// which ends in `-wal`, or of its `-shm` file. Where it is not UTF-8 it cannot name the file, as a String cannot.
  public let path: String
  public let loss: Loss

  /// For a test of the program that acts on one: `db.lostFiles()` makes those that are true.
  public init(path: String, loss: Loss) {
    self.path = path
    self.loss = loss
  }

  /// The address of README's steps for a program whose files are lost, as `SQLiteError.addressOfTheSteps` is of an error: a program with
  /// words of its own tells this one in them. `description` has it too. It is never nil, as each lost file leads to the same steps.
  public var addressOfTheSteps: String { Self.steps.address }

  private static let steps = ReadmeSteps.watchTheFilesOfAnOpenDatabase

  /// What was found, what is not to be done now, and the link to the steps, in this order: a log can cut the rest off a long message, and
  /// the path is of any length. README says under "Show an error to a person" within how many bytes all of it is.
  public var description: String { words.text }

  private var words: Words {
    "\(whatWasFound), which this program has open as a part of its database. It may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so, delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of \(Self.steps) in their order. What it writes can be gone, with its end or before"
  }

  /// For words that say the rest once for several files.
  var whatWasFound: String {
    switch loss {
    case .missing: "nothing is at `\(path)` any more"
    case .replaced: "another file is at `\(path)`"
    case .emptied: "the file at `\(path)` was emptied"
    }
  }
}

extension [SQLiteLostFile] {
  var whatWasFound: String { map(\.whatWasFound).joined(separator: "; ") }
}
