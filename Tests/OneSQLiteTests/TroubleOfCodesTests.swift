import TestSupport
import Testing

@testable import OneSQLite

/// README's "Show an error to a person": its function, over each code that it names. An error is made of the code here, as a file
/// that may not be written any more (8) and a `-shm` file that is held for the ten seconds of SQLite's own tries (15) are hard to
/// bring about. TroubleTests has the errors that the package throws.
@Suite struct TroubleOfCodesTests {
  private func failure(_ extendedCode: Int32, filesChanged: Bool = false) -> SQLiteFailure {
    SQLiteFailure(
      code: extendedCode & 0xff, extendedCode: extendedCode, message: "M", sql: "", step: .open,
      busyTimeout: .seconds(1), log: nil,
      filesChangedDuringTheOpen: filesChanged
        ? SQLiteFilesOfARefusedOpen(lost: [], backAgain: [.database]) : nil)
  }

  @Test func aCallThatFoundTheFilesLostIsOfALostDatabase() {
    let met = lossMet(afterLooksThatNamed: [SQLiteLostFile(.log, path: "l", loss: .missing)])
    #expect(trouble(of: .filesAreLost(met, step: .emptyWriteAheadLog, log: "l")) == .lost)
  }

  @Test(
    arguments: [
      (5, .heldByAnother), (15, .heldByAnother), (8, .disk), (10, .disk), (13, .disk),
      (11, .damaged), (522, .damaged), (26, .noDatabase), (267, .indexDoesNotFit), (1, nil),
      (14, nil),
      (21, nil),
    ] as [(Int32, Trouble?)])
  func eachCodeHasItsKindInACallAndInAnOpen(_ code: Int32, _ kind: Trouble?) {
    #expect(trouble(of: .failed(failure(code))) == kind ?? .other)
    #expect(failure(code).isOfDamagedFiles == [11, 26, 267, 522].contains(code))
    #expect(failure(code).isOfAFullDisk == (code == 13))
    #expect(trouble(of: .cannotWriteCopy(path: "p", failure(code))) == kind ?? .other)
    #expect(trouble(of: .cannotOpen(path: "p", log: nil, failure(code))) == kind ?? .notOpened)
    #expect(
      trouble(of: .cannotOpen(path: "p", log: nil, failure(code, filesChanged: true)))
        == .filesChangedDuringTheOpen,
      "files that changed count before the code")
  }
}
