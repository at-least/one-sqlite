/// A file of a database that is open here, where the path no longer leads to it or it was emptied: see `db.lostFiles()`. An open that is
/// refused names the files that changed under it by this too, in `SQLiteFilesOfARefusedOpen.lost`, and there the words and the steps are those of
/// the `SQLiteError`, and not `description` and `addressOfTheSteps` here.
public struct SQLiteLostFile: Hashable, Sendable, CustomStringConvertible {
  /// Which of the three files of a database it is.
  public enum Kind: Hashable, Sendable, CaseIterable {
    /// The database's own file, whatever its name ends in.
    case database
    /// The write-ahead log, which has the last writes until they are copied into the database's file.
    case log
    /// The `-shm` file, by which the programs that have the database open share what is in the log. It holds no row.
    case sharedMemory

    /// In a sentence for a person.
    var named: String {
      switch self {
      case .database: "the database's own file"
      case .log: "the log (`-wal`)"
      case .sharedMemory: "the `-shm` file"
      }
    }
  }

  public enum Loss: Hashable, Sendable {
    /// The file was deleted or moved, and nothing is at the path, or a folder on the way is gone, is one that this process may not search, or
    /// is a link that leads nowhere. By each of these the system says that the program does not get to its file there. Where the system
    /// fails to say what is at the path, as for a fault of the disk, no file is told as lost: `db.lostFiles()` throws.
    case missing
    /// The file was deleted or moved, and something else is at the path: another file, or a link, also one that leads to the very file.
    /// By such a link another program opens the file with a log and a `-shm` file beside the link's target, and the two programs
    /// write over each other's commits.
    case replaced
    /// The file is at the path and holds nothing, or one byte alone, which SQLite takes for nothing. Of the
    /// database's file alone: a log of no bytes is one that was emptied into the file, as `emptyWriteAheadLog()` leaves it, and a
    /// `-shm` file is not looked at for its size.
    case emptied
  }

  public let kind: Kind
  /// The whole path as SQLite opened it, each link in the caller's path followed: that of the database's file, or that with `-wal` or `-shm`
  /// after it. Where it is not UTF-8 it cannot name the file, as a String cannot.
  ///
  /// So it is another text than the path that the program gave wherever a folder on the way is a link, as macOS's folder for temporary files
  /// is: `/var` there is a link to `/private/var`. A test of a program compares `kind` and `loss`, and not the path.
  public let path: String
  public let loss: Loss

  /// For a test of the program that acts on one: `db.lostFiles()` and a refused open make those that are true.
  public init(_ kind: Kind, path: String, loss: Loss) {
    self.kind = kind
    self.path = path
    self.loss = loss
  }

  /// The address of README's steps for a program whose files are lost, as `SQLiteError.addressOfTheSteps` is of an error: a program with
  /// words of its own tells this one in them. `description` has it too. It is never nil, as each lost file of a database that is open leads to the same steps.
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
    case .emptied: "the file at `\(path)` was emptied (it has one byte at the most)"
    }
  }
}
