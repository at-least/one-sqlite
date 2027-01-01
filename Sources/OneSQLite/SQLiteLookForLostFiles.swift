/// What one look for lost files learned of each of the three files of a database: `db.lossMet` has it in `SQLiteLossMet.looks`, and
/// `SQLiteError.filesAreLost` of a call. A file that is in neither list was at its path, and the database's own had bytes.
///
/// The one look of a refused open (`SQLiteError.filesAreLost` with the step `.open`) is made without the database that has the files: of its own
/// file it does not say whether it has bytes, so none is told as emptied.
public struct SQLiteLookForLostFiles: Hashable, Sendable {
  /// Each file that was lost, and how, in the order of `SQLiteLostFile.Kind`.
  public let lost: [SQLiteLostFile]
  /// Each file of which it is not known whether it is lost, in the same order: the system did not say what is at its path, or, of the database's own
  /// file, how long it is; or, in the look of a refused open, the database had not opened it yet, or knew no number of it that stays the same. It can have been there as it was, and it can have been gone, or another program's.
  public let notAnswered: [SQLiteLostFile.Kind]

  /// For a test of the program that acts on one: `db.lossMet` gives those that are true. The files are put into the order of
  /// `SQLiteLostFile.Kind`, whatever theirs is here. With both lists empty it is a look that found every file at its path.
  public init(lost: [SQLiteLostFile], notAnswered: [SQLiteLostFile.Kind]) {
    for kind in SQLiteLostFile.Kind.allCases {
      let times = lost.count { $0.kind == kind } + notAnswered.count { $0 == kind }
      guard times <= 1 else {
        fatalError(
          "SQLiteLookForLostFiles(lost:notAnswered:) was given .\(kind) \(times) times, wanted each file once at the most, in one of the two lists: a look learns one thing of a file, that it is lost, that the system did not say, or, where neither list names it, that it is there"
        )
      }
    }
    self.lost = SQLiteLostFile.Kind.allCases.compactMap { kind in lost.first { $0.kind == kind } }
    self.notAnswered = SQLiteLostFile.Kind.allCases.filter(notAnswered.contains)
  }

  /// Whether every file was at its path, the database's own with bytes in it, which the system said of each.
  var foundEveryFile: Bool { lost.isEmpty && notAnswered.isEmpty }

  /// For words that tell several looks.
  var whatWasFound: String {
    if foundEveryFile { return "no file was lost any more" }
    let unanswered = notAnswered.map { "the system did not say whether \($0.named) is lost" }
    return (lost.map(\.whatWasFound) + unanswered).joined(separator: "; ")
  }
}
