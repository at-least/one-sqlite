import Foundation
import TestSupport
import Testing

/// The property of an exit test's result that has what its program wrote on its standard error. In two pieces, as the rule below reads this
/// file too, and would refuse the name standing here whole.
private let content = "standardError" + "Content"

// iOS has no Process to run git.
#if !os(iOS)
  /// The macro of an exit test fails by itself where its program ended another way than wanted, but where no byte of the standard error came
  /// it says nothing. A test that decodes the bytes by itself then fails as if the program had said other words. `standardError(_:endedBy:)`
  /// takes `some Any` for the status, as TestSupport does not import Testing: that it is given the status of the same program is held here.
  @Suite struct ExitTestWordsTests {
    @Test func whatTheProgramOfAnExitTestWroteIsReadByStandardErrorAlone() async throws {
      try await refuseStandardErrorsReadOtherwise(in: packageRoot)
    }

    struct Planted: Sendable, CustomTestStringConvertible {
      let testDescription: String
      let source: String
      /// The line refused, and nil where nothing is.
      let line: Int?
      /// By whose name the refusal writes the call.
      var name = "ended"
    }

    @Test(arguments: [
      Planted(
        testDescription: "asked for and read by the call",
        source: """
          let ended = try await #require(processExitsWith: .failure, observing: [\\.\(content)]) {}
          let said = try standardError(ended.\(content), endedBy: ended.exitStatus)
          """, line: nil),
      Planted(
        testDescription: "both on several lines, as swift format wraps them",
        source: """
          let stopped = try await #require(
            processExitsWith: .failure,
            observing: [
              \\.standardOutputContent,
              \\.\(content),
            ]
          ) {}
          let said = try standardError(
            stopped.\(content),
            endedBy: stopped.exitStatus)
          """, line: nil),
      Planted(
        testDescription: "decoded as UTF8.self",
        source: "\nlet said = String(decoding: ended.\(content), as: UTF8.self)\n", line: 2),
      Planted(
        testDescription: "made a String by its encoding",
        source: "let said = String(bytes: ended.\(content), encoding: .utf8)\n", line: 1),
      Planted(
        testDescription: "given a name and decoded on the next line",
        source: """
          let bytes = ended.\(content)
          let said = String(decoding: bytes, as: UTF8.self)
          """, line: 1),
      Planted(
        testDescription: "the status of another program",
        source: "let said = try standardError(one.\(content), endedBy: other.exitStatus)\n",
        line: 1, name: "one"),
      Planted(
        testDescription: "something else in place of the status",
        source: "let said = try standardError(ended.\(content), endedBy: \"it\")\n", line: 1),
      Planted(
        testDescription: "a call of another name",
        source: "let said = try myStandardError(ended.\(content), endedBy: ended.exitStatus)\n",
        line: 1),
      Planted(
        testDescription: "a key path outside of the list",
        source: "let path = \\ExitTest.Result.\(content)\n", line: 1),
      Planted(
        testDescription: "wrong below one that is right",
        source: """
          let said = try standardError(ended.\(content), endedBy: ended.exitStatus)
          #expect(!ended.\(content).isEmpty)
          """, line: 2),
    ])
    func eachOtherWayToReadItIsRefused(_ planted: Planted) async throws {
      try await withScratch { checkout in
        let folder = checkout.appending(path: "Tests/OneSQLiteTests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(planted.source.utf8).write(to: folder.appending(path: "PlantedTests.swift"))
        // the rule reads the files git lists
        _ = try await answer(
          ["git", "init", "-q"], in: checkout, fix: "git's words above say what it lacks")
        guard let line = planted.line else {
          return try await refuseStandardErrorsReadOtherwise(in: checkout)
        }
        let refused = await #expect(throws: TestSupportFailure.self) {
          try await refuseStandardErrorsReadOtherwise(in: checkout)
        }
        let words = refused?.description ?? "nothing"
        let stands = planted.source.split(separator: "\n", omittingEmptySubsequences: false)[
          line - 1]
        #expect(
          words.hasPrefix("Tests/OneSQLiteTests/PlantedTests.swift:\(line): `\(stands)` "),
          "the refusal says: \(words)")
        #expect(!words.contains("\n"), "one place is wrong, and the refusal says: \(words)")
        #expect(
          words.hasSuffix(
            "write try standardError(\(planted.name).\(content), endedBy: \(planted.name).exitStatus), of TestSupport"
          ), "the refusal says: \(words)")
      }
    }
  }

  /// A comment that has the name is refused as code is. Each boundary of a word is a simple one: by Unicode's, which Swift takes where nothing
  /// is said, `ended.exitStatus` is one word.
  private func refuseStandardErrorsReadOtherwise(in checkout: URL) async throws {
    let askedFor = try Regex("\\bobserving:\\s*\\[[^\\]]*\\]").wordBoundaryKind(.simple)
    let read = try Regex(
      "\\bstandardError\\(\\s*(\\w+)\\.\(content)\\s*,\\s*endedBy:\\s*(\\w+)\\.exitStatus\\s*\\)",
      as: (Substring, Substring, Substring).self
    ).wordBoundaryKind(.simple)
    var faults: [String] = []
    for file in try await filesGitLists(in: checkout, under: ["Tests"])
    where file.hasSuffix(".swift") {
      let source = try text(of: file, in: checkout)
      let right =
        source.ranges(of: askedFor)
        + source.matches(of: read).filter { $0.output.1 == $0.output.2 }.map(\.range)
      for place in source.ranges(of: content)
      where !right.contains(where: { $0.contains(place.lowerBound) }) {
        let before = source[..<place.lowerBound]
        let line = source[source.lineRange(for: place)].trimmingCharacters(
          in: .whitespacesAndNewlines)
        let name =
          before.firstMatch(of: #/\b([a-z]\w*)\.$/#.wordBoundaryKind(.simple))?.output.1 ?? "ended"
        faults.append(
          "\(file):\(before.count { $0 == "\n" } + 1): `\(line)` has what the program of an exit test wrote on its standard error, wanted in the list after observing: or in the one call that reads it, with the status of the same program: where no byte came, the test would fail as if the program had said other words, with neither its status nor the reason; write try standardError(\(name).\(content), endedBy: \(name).exitStatus), of TestSupport"
        )
      }
    }
    guard faults.isEmpty else { throw TestSupportFailure(faults.joined(separator: "\n")) }
  }
#endif
