import Foundation
import OneSQLite
import TestSupport
import Testing

@testable import OneSQLiteTesting

@Suite struct ExtendedCodesTests {
  @Test func eachCodeHasAsManyExtendedOnesAsTheHeaderOfTheSQLiteCarriedDefines() throws {
    let header = try String(
      contentsOf: packageRoot.appending(path: "Sources/CSQLite/include/sqlite3.h"), encoding: .utf8)
    var codes: [Substring: Int32] = [:]
    for found in header.matches(of: #/(?m)^\#define (SQLITE_[A-Z]+) +([0-9]+) /#)
    where codes[found.1] == nil {
      codes[found.1] = Int32(found.2)
    }
    var kinds: [Int32: Set<Int32>] = [:]
    for found in header.matches(
      of: #/(?m)^\#define SQLITE_[A-Z_0-9]+ +\((SQLITE_[A-Z]+) *\| *\(([0-9]+)<<8\)\)/#)
    {
      let code = try #require(codes[found.1], "no code is defined as \(found.1)")
      kinds[code, default: []].insert(try #require(Int32(found.2)))
    }
    for (code, count) in extendedCodesOfSQLite.sorted(by: { $0.key < $1.key }) {
      #expect(codes.values.contains(code))
      #expect(
        kinds[code, default: []] == Set(count == 0 ? [] : Array(1...count)),
        "write the count of these for \(code) into extendedCodesOfSQLite in OneSQLiteTesting's ErrorsOfNoCall.swift"
      )
    }
  }

  /// Every error that OneSQLiteTesting makes of a call: a program goes by the values, and a person by the words.
  @Test(arguments: [
    SQLiteFailingCall.statement("SELECT 1"), .beginRead, .beginWrite, .commit, .endRead,
    .foreignKeyCheck, .vacuum, .vacuumCheckpoint, .emptyWriteAheadLog, .lostFiles,
    .writeCopy(to: "/copy.db"), .close,
  ])
  func theValuesAndTheWordsOfAnErrorAgreeForEachCodeAtEachStep(_ call: SQLiteFailingCall) {
    var (made, damaged) = (0, 0)
    for (code, kinds) in extendedCodesOfSQLite {
      for kind in 0...kinds {
        // refused where no such call throws the code
        guard
          let error = try? errorOfACall(
            call, extendedCode: code | kind << 8, onDatabaseAt: "/app.db")
        else { continue }
        made += 1
        let words = error.description
        #expect((error.openAgain == .notBeforeTheSteps) == words.contains("not end it"), "\(words)")
        #expect((error.addressOfTheSteps != nil) == words.contains("not end it"), "\(words)")
        if let address = error.addressOfTheSteps { #expect(words.contains(address), "\(words)") }
        let failure: SQLiteFailure? =
          switch error {
          case .failed(let failure), .cannotWriteCopy(_, let failure): failure
          default: nil
          }
        guard failure?.isOfDamagedFiles == true else { continue }
        damaged += 1
        #expect(error.openAgain == .notBeforeTheSteps, "\(words)")
        #expect(!words.contains("a later write"), "\(words)")
      }
    }
    #expect(made > 0)
    // 11 with its three kinds, 26, and 522. A close is held up by none of them but damage, and a read at its end
    // refused by nothing else, and so neither by 267
    #expect(damaged == (call == .lostFiles ? 1 : [.close, .endRead].contains(call) ? 5 : 6))
  }

  /// Every error that OneSQLiteTesting makes of an open that SQLite refused.
  @Test func anOpenThatWasRefusedSaysForEachCodeWhenItCanGoThrough() throws {
    let wanted: [Int32: SQLiteOpenAgain] = [
      1: .notBeforeSomethingIsMended, 5: .canGoThroughByItself, 7: .canGoThroughByItself,
      8: .notBeforeSomethingIsMended, 10: .notBeforeSomethingIsMended, 11: .notBeforeTheSteps,
      13: .notBeforeSomethingIsMended, 14: .notBeforeSomethingIsMended, 15: .canGoThroughByItself,
      26: .notBeforeTheSteps,
    ]
    var made: Set<Int32> = []
    for (code, kinds) in extendedCodesOfSQLite {
      for kind in 0...kinds {
        let extended = code | kind << 8
        // refused where no open is refused with the code
        guard let error = try? errorOfAnOpen(extendedCode: extended, ofDatabaseAt: "/app.db")
        else { continue }
        made.insert(code)
        // a page that is gone from the file or its log
        let answer = extended == 522 ? .notBeforeTheSteps : wanted[code]
        #expect(error.openAgain == answer, "\(extended): \(error)")
        #expect((error.addressOfTheSteps != nil) == (answer == .notBeforeTheSteps), "\(error)")
      }
    }
    #expect(made == Set(wanted.keys))
  }
}
