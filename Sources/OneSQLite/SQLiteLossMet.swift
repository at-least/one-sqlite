/// What the looks for lost files found on one database, from its open on: which files were lost, and whether they were found again since. It is
/// what `db.lossMet` gives, and by what `db.close()` and `db.emptyWriteAheadLog()` refuse, also where every file is at its path again.
public struct SQLiteLossMet: Hashable, Sendable, CustomStringConvertible {
  /// Each different answer of the looks once, in the order in which it first came. The first names a file. An empty one says that a look
  /// named no file after one had been lost: a file was back at its path by then, or had bytes again.
  ///
  /// Three files that can each be lost in a few ways bound their number, however long the database is open.
  public let answers: [[SQLiteLostFile]]

  /// For a test of the program that acts on one: `db.lossMet` gives those that are true.
  ///
  /// `answers` is as `db.lossMet` has it: the first names a file, as without a loss there is no value, and `[]` in a later place stands for a
  /// look that named none after it.
  public init(answers: [[SQLiteLostFile]]) {
    guard answers.first?.isEmpty == false else {
      fatalError(
        "SQLiteLossMet(answers:) was given \(answers.isEmpty ? "no answer" : "an empty answer as the first"), wanted one that names a lost file first, as SQLiteLossMet(answers: [[SQLiteLostFile(.log, path: \"/data/app.db-wal\", loss: .missing)]]): where no file was lost, `db.lossMet` is nil"
      )
    }
    self.answers = answers
  }

  /// Whether, by the losses met, a copy that `db.writeCopy(to:)` writes now can lack rows for good, with no error. It lets go of what the
  /// connection that writes it has in its memory, which can be the last place that has them, so where this is true no copy is written before
  /// README's steps say so. False says nothing of damage, for which `db.damageMet` is asked too, nor of what `db.lostFiles()` does not see.
  ///
  /// It is false where each answer names the database's own file as missing, and the log too where the `-shm` file is named, and names neither
  /// of these two as replaced: nobody can have written into the file by its path then. It is true by any one answer of these, whatever came
  /// after it, as a later one may not show it any more:
  /// - The database's own file is not named, while another is: it is at its path, where a program that opens it without its log, or by another
  ///   `-shm` file, can write over its rows.
  /// - It is replaced: a program that opened the other file can have marked the log as written into the file, which was that other one.
  /// - It was emptied: what the log does not have is gone from it.
  /// - The log or the `-shm` file is replaced: a program made that one as it opened the path, and there was a file at the path then.
  /// - The `-shm` file is named and the log is not: by another `-shm` file a program can have written over rows in the log, while there was a
  ///   file.
  /// - No file is named any more, after one was lost: the file at the path is the program's own, and can have what another program wrote
  ///   while it was elsewhere.
  public var aCopyCanLackRows: Bool { answers.contains(where: Self.aCopyCanLackRows(after:)) }

  private static func aCopyCanLackRows(after answer: [SQLiteLostFile]) -> Bool {
    func loss(of kind: SQLiteLostFile.Kind) -> SQLiteLostFile.Loss? {
      answer.first { $0.kind == kind }?.loss
    }
    if loss(of: .database) != .missing { return true }
    if loss(of: .log) == .replaced || loss(of: .sharedMemory) == .replaced { return true }
    return loss(of: .sharedMemory) != nil && loss(of: .log) == nil
  }

  /// Where README says what is to be done, for a link beside the message.
  public var addressOfTheSteps: String { Self.steps.address }

  /// In words, what was met, what is safe until somebody has read the steps, and their address. The paths come last, as nothing bounds their
  /// length and a log can cut the words.
  public var description: String { words.text }

  private static let steps = ReadmeSteps.watchTheFilesOfAnOpenDatabase

  private var words: Words {
    let since: Words =
      answers.contains([])
      ? ", and a later look found none lost any more: what is at the path can have what another program wrote meanwhile"
      : ""
    let copy: Words =
      aCopyCanLackRows
      ? ", write no copy with it, which could lack rows that its memory alone has" : ""
    return
      "a file of this open database was lost\(since). This program may be the last to have the rows, as long as it runs: while it does, do not end it before a step says so\(copy), delete nothing, put nothing at the path, let no program start that opens it, and go by the steps of \(Self.steps) in their order. What was lost: \(whatWasFound)"
  }

  /// In the order in which the looks found it, for the words of an error that says itself what is safe.
  var whatWasFound: String {
    answers.map { $0.isEmpty ? "no file was lost any more" : $0.whatWasFound }.joined(
      separator: ", then ")
  }
}
