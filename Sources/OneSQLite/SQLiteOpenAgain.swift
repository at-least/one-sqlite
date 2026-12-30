/// Whether a program may open the path of a database again by itself after an error, at once or as its supervisor starts it the next
/// time: see `SQLiteError.openAgain`.
public enum SQLiteOpenAgain: Hashable, Sendable {
  /// No. The next open can succeed and cost rows that could still be saved, by another file, or without the last writes. A person
  /// takes the steps first that the error's words lead to (`SQLiteError.addressOfTheSteps`). A program that ends for such an error
  /// does so in a way after which nothing starts it again: README says how under "Show an error to a person". The one exception is a program
  /// whose rows can be read again from elsewhere: `SQLiteFilesOfARefusedOpen.writesCanBeLost` says of a refused open what it does.
  case notBeforeTheSteps
  /// It costs no row and is of no use, as each open is refused until a person has mended something: a path that is wrong, or at which a
  /// folder is, a right that this process lacks, a disk that is full or fails. It stands also for an error that does not tell
  /// whether it passes by itself, so that no program is started for ever.
  case notBeforeSomethingIsMended
  /// Yes. What refused the open passes by itself, as another connection's lock, too many open files, no thread or no memory; or
  /// the error is no word against the files.
  case canGoThroughByItself
}

extension SQLiteError {
  /// Whether a program may open the path again by itself after this error. It goes by the error's words: where these say what is not to
  /// be done before the steps were taken, it is `.notBeforeTheSteps`.
  ///
  /// Of an error of a call on a database that is open it says that as well, for the program that would end by it: `.notBeforeTheSteps`
  /// where the words say not to end this program, also where they say so only for a database whose files were lost or damaged, which
  /// `db.lostFiles()` and the words tell more of. **Such a program does not end by itself either.** Every other error of such a call, as
  /// of a mistake in a statement, is `.canGoThroughByItself`: nothing in it is against an open, though the call fails again.
  public var openAgain: SQLiteOpenAgain {
    switch self {
    case .noFile, .emptyFile, .logWithoutDatabase, .filesAreLost: .notBeforeTheSteps
    case .cannotOpen(_, _, let failure): failure.openAgainOnceRefused
    case .fileExists: .notBeforeSomethingIsMended
    case .failed(let failure):
      failure.wordsOfACallSayNotToEnd ? .notBeforeTheSteps : .canGoThroughByItself
    case .cannotWriteCopy(_, let failure):
      failure.wordsOfACopySayNotToEnd ? .notBeforeTheSteps : .canGoThroughByItself
    case .busy, .constraint, .noStatement, .severalStatements, .transactionControl,
      .connectionSetting, .nulInSQL, .notANumber, .handParameter, .valueNotAParameter,
      .valueOrdersNothing, .listTakenForOneValue, .wrongCall, .writeInRead, .severalRows, .noRow,
      .noValue, .writeOfWhatIsRead, .notOneColumn, .nothingInserted, .notAnInsert,
      .insertWithoutRowid, .notUTF8, .noSuchColumn, .ambiguousColumn, .mismatch, .dateOutOfRange,
      .transactionEnded, .closed, .timedOut, .rolledBack, .foreignKeyViolations:
      .canGoThroughByItself
    }
  }
}
