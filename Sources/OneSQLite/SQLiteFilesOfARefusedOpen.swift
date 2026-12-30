/// What an open that was refused knows of the three files of the database, where it saw one of them change under it:
/// `SQLiteFailure.filesChangedDuringTheOpen` has it. It names each file once at the most. One that it does not name was found at its path, as the
/// open had opened it, by each question that the open asked.
///
/// **A program whose database can be made again, as a cache, decides by `writesCanBeLost`** whether it goes on with the files or makes new ones.
/// Which file can have taken writes along:
/// - *The database's own file and the log can*, in whichever list they are. The rows are in these two, the last ones in the log alone.
/// - *The `-shm` file cannot.* It holds no row, and SQLite makes it anew from the log.
public struct SQLiteFilesOfARefusedOpen: Hashable, Sendable, CustomStringConvertible {
  /// Each file that was not at its path any more as the open asked last, in the order of `SQLiteLostFile.Kind`: `.missing` where nothing was there,
  /// and `.replaced` where something else was. A log that was deleted can be told as `.replaced`, as the open's own next connection makes another
  /// at its path. None is told as `.emptied`: an open does not look for a file that was written over in its place.
  ///
  /// The `path` and `loss` of each say all that is known. **Its `description` and its `addressOfTheSteps` are not for it**: they speak of a
  /// database that is open, and lead to the steps for one. Those of the refused open are in the words of the `SQLiteError`, and
  /// `SQLiteError.addressOfTheSteps` has their address.
  public let lost: [SQLiteLostFile]
  /// Each file that was not the same for all connections of the open, or was away from its path for a time, and that was found there again as the
  /// open asked last, in the same order. Another program can have opened what was there meanwhile, and have written into it.
  public let backAgain: [SQLiteLostFile.Kind]
  /// Each file of which the open cannot say whether it changed, in the same order: the system did not say what is at its path, or the open had not
  /// opened it yet, or it was gone before the open had noted which file it was, and what is at the path now can be that one or another.
  public let notKnown: [SQLiteLostFile.Kind]
  /// Whether the path that the open was given leads to another file now than to the one that it had opened, or to none, as a link in it was pointed
  /// elsewhere. The file that was opened can be whole at its own path, and is in one of the lists only for what became of it there.
  public let aLinkLeadsElsewhere: Bool

  /// For a test of the program that acts on one: the refused open makes those that are true. The files are put into the order of
  /// `SQLiteLostFile.Kind`, whatever theirs is here.
  public init(
    lost: [SQLiteLostFile], backAgain: [SQLiteLostFile.Kind] = [],
    notKnown: [SQLiteLostFile.Kind] = [], aLinkLeadsElsewhere: Bool = false
  ) {
    let kinds = SQLiteLostFile.Kind.allCases
    let named = lost.map(\.kind) + backAgain + notKnown
    for kind in kinds {
      let times = named.count { $0 == kind }
      guard times <= 1 else {
        fatalError(
          "SQLiteFilesOfARefusedOpen(lost:backAgain:notKnown:aLinkLeadsElsewhere:) was given .\(kind) \(times) times, wanted each file once at the most, in one of the three lists: a file is lost, or back again, or nothing is known of it"
        )
      }
    }
    guard !named.isEmpty || aLinkLeadsElsewhere else {
      fatalError(
        "SQLiteFilesOfARefusedOpen(lost:backAgain:notKnown:aLinkLeadsElsewhere:) was given no file and no link, wanted one at the least, as SQLiteFilesOfARefusedOpen(lost: [SQLiteLostFile(.log, path: \"/data/app.db-wal\", loss: .missing)]): where an open saw no change, `filesChangedDuringTheOpen` is nil"
      )
    }
    self.lost = kinds.compactMap { kind in lost.first { $0.kind == kind } }
    self.backAgain = kinds.filter(backAgain.contains)
    self.notKnown = kinds.filter(notKnown.contains)
    self.aLinkLeadsElsewhere = aLinkLeadsElsewhere
  }

  /// Whether writes can be gone, or be in another file than the one that the next open finds: false only where the `-shm` file is all that this
  /// names. A program whose rows can be read again from elsewhere makes its database anew at a new path where this is true, and keeps it where it is false.
  ///
  /// **False is of the change alone**: the database's own file and the log were found at their paths, and the next open reads every row that is in
  /// them. It does not say that no other program has the database open. One that has goes on by the `-shm` file that is gone, and it and the next
  /// one to open the path write over each other's rows. So a program opens the path again by itself only where it knows that no other has the
  /// database open, itself included, and otherwise goes by the steps to which the error leads, for which `SQLiteError.openAgain` is
  /// `.notBeforeTheSteps` in either case.
  ///
  /// Nor does it say anything of a file that was written over in its place meanwhile, as by `cp`, which no open looks for.
  ///
  /// True does not say that a write is gone. Where the log was lost and the file was there `SQLiteFailure.lostLog` says what became of the writes in it.
  public var writesCanBeLost: Bool {
    aLinkLeadsElsewhere
      || (lost.map(\.kind) + backAgain + notKnown).contains { $0 != .sharedMemory }
  }

  /// What was found, for a log. What to do is in the words of the `SQLiteError`, and not here.
  public var description: String {
    (lost.map(\.whatWasFound)
      + backAgain.map { "\($0.named) was another or none for a time, and is back" }
      + notKnown.map { "of \($0.named) it is not known whether it changed" }
      + (aLinkLeadsElsewhere ? ["a link in the path leads elsewhere than before"] : []))
      .joined(separator: "; ")
  }
}
