import Foundation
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
}
