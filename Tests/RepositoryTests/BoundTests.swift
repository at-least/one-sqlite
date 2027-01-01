import Foundation
import TestSupport
import Testing

#if !os(iOS)
  /// A function or a type declared under Tests: from its first line to the brace that closes the one it opens, with its comments,
  /// its strings and its regular expressions left out. By these the file of a suite is followed to what it calls, in its own target
  /// and in TestSupport, and each call followed on.
  private struct Declaration: Hashable {
    let file: String
    let name: String
    /// Whether `private` or `fileprivate` stands before the keyword of its first line: then no other file calls it.
    let isPrivate: Bool
    let code: String
    /// Where its first line begins in its file, in characters: two of one name are told apart by it.
    let at: Int

    /// The target of a file under Tests: `Tests/<target>`.
    var target: String { file.split(separator: "/").prefix(2).joined(separator: "/") }

    /// Each one in `sources`, which are the Swift files under Tests by their paths from the root of the package.
    static func each(in sources: [String: String]) -> [Declaration] {
      // a line that begins a declaration: its indentation, its attributes, its modifiers, the keyword and the name
      let pattern =
        #/(?m)^([ \t]*)((?:@[\w.]+(?:\([^()\n]*\))?[ \t]*)*(?:(?:public|private|fileprivate|internal|final|static|override|indirect|mutating|nonisolated|isolated)[ \t]+)*(?:func|struct|class|enum|actor|extension|protocol)[ \t]+([A-Za-z_][A-Za-z0-9_]*))/#
      var all: [Declaration] = []
      for file in sources.sorted(by: { $0.key < $1.key }) {
        let whole = file.value
        let characters = Array(whole)
        // the number in `characters` of each character of `whole`
        var number: [String.Index: Int] = [:]
        for (n, index) in whole.indices.enumerated() { number[index] = n }
        for found in whole.matches(of: pattern) {
          let start = number[found.range.lowerBound] ?? 0
          let first = String(
            characters[start..<(number[found.range.upperBound] ?? characters.count)])
          let code = Self.code(of: characters, from: start)
          all.append(
            Declaration(
              file: file.key, name: String(found.3),
              isPrivate: first.contains(#/\b(?:private|fileprivate)\b/#),
              code: code, at: start))
        }
      }
      return all
    }

    /// The code in `characters` from `start`: to the brace that closes the first one opened, or to the end. A comment ends with
    /// its line, a regular expression at the `/#` that ends it, a string of one line at the quote that no backslash comes before and
    /// one of many lines (`"""`) at the next `"""`, and what an interpolation `\(` holds is gone with the string, whatever is in it.
    static func code(of characters: [Character], from start: Int) -> String {
      enum State {
        case string(ofManyLines: Bool)
        case interpolation(depth: Int)
      }
      func two(_ a: Character, _ b: Character, at i: Int) -> Bool {
        i + 1 < characters.count && characters[i] == a && characters[i + 1] == b
      }
      func three(_ a: Character, at i: Int) -> Bool {
        i + 2 < characters.count && characters[i] == a && characters[i + 1] == a
          && characters[i + 2] == a
      }
      var (kept, i, states, depth) = ([Character](), start, [State](), 0)
      while i < characters.count {
        switch states.last {
        case nil, .interpolation:
          if two("/", "/", at: i) {
            while i < characters.count, characters[i] != "\n" { i += 1 }
          } else if two("#", "/", at: i) {
            while i < characters.count, !two("/", "#", at: i) { i += 1 }
            i += 2
          } else if characters[i] == "\"" {
            let ofManyLines = three("\"", at: i)
            states.append(.string(ofManyLines: ofManyLines))
            i += ofManyLines ? 3 : 1
          } else {
            if case nil = states.last {
              kept.append(characters[i])
              // the declaration ends at the brace that closes the one it opened
              if characters[i] == "{" {
                depth += 1
              } else if characters[i] == "}", depth == 1 {
                return String(kept)
              } else if characters[i] == "}" {
                depth -= 1
              }
            }
            if case .interpolation(let depth) = states.last {
              if characters[i] == "(" {
                states[states.count - 1] = .interpolation(depth: depth + 1)
              }
              if characters[i] == ")" {
                if depth == 1 {
                  states.removeLast()
                } else {
                  states[states.count - 1] = .interpolation(depth: depth - 1)
                }
              }
            }
            i += 1
          }
        case .string(let ofManyLines):
          if characters[i] == "\\" {
            if i + 1 < characters.count, characters[i + 1] == "(" {
              states.append(.interpolation(depth: 1))
            }
            i += 2
          } else if ofManyLines {
            if three("\"", at: i) {
              states.removeLast()
              i += 3
            } else {
              i += 1
            }
          } else if characters[i] == "\"" {
            states.removeLast()
            i += 1
          } else if characters[i] == "\n" {
            // no string of one line holds a line feed: the quote that began this was one of a regular expression's
            states.removeLast()
          } else {
            i += 1
          }
        }
      }
      return String(kept)
    }

    /// The names this calls, which are written before `(`.
    var calledNames: Set<String> {
      Set(code.matches(of: #/([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(/#).map { String($0.1) })
    }

    /// What the calls of this declaration are, among `declarations`: what the file of this declaration declares under a name
    /// called, and what the rest of its target and TestSupport declare under it without `private`, which no other file can call.
    func callees(of called: Set<String>, byName: [String: [Declaration]]) -> Set<Declaration> {
      Set(
        called.flatMap { name in
          (byName[name] ?? []).filter {
            $0.file == file
              || (!$0.isPrivate && ($0.target == target || $0.target == "Tests/TestSupport"))
          }
        })
    }

    /// Whether this writes one of `names`, called or not.
    func writes(oneOf names: [String]) -> Bool {
      code.matches(of: #/[A-Za-z_][A-Za-z0-9_]*/#).contains { names.contains(String($0.0)) }
    }
  }

  /// one-gate.json is no Swift, and the programs that tests start do not have TestSupport: neither can make its numbers from
  /// `patience`.
  @Suite struct BoundTests {
    private struct Gate: Decodable {
      struct Part: Decodable {
        let checks: [Run]
        let steps: [Run]
      }
      struct Run: Decodable {
        struct Tests: Decodable {
          let targets: [String]
          let suites: [String]?
        }
        let check: String?
        let step: String?
        let tests: Tests?
        let stopsAfter: Int?
        let stopsWhenSilent: Int?
        enum CodingKeys: String, CodingKey {
          case check, step
          case tests = "swift-test"
          case stopsAfter = "stops-after"
          case stopsWhenSilent = "stops-when-silent"
        }
      }
      let parts: [Part]
    }

    /// The calls at the end of every wait of TestSupport and of Child: a declaration that calls one waits, and one that calls a
    /// declaration that waits waits too. A wait that ends in another call is added here.
    private static let waits = ["wait", "waitFor", "until", "toItsEnd", "readLine"]

    /// The bounds of TestSupport that are longer than `patience`: a declaration that writes one waits long, as a busy timeout
    /// of its own or of a call that it makes.
    private static let longWaits = ["patienceForLongWork", "longerThanPatience"]

    @Test func theGateStopsNoTestsBeforeAWaitThatNeverEndsHasSaidSo() throws {
      let gate = try JSONDecoder().decode(
        Gate.self, from: Data(try text(of: "one-gate.json", in: packageRoot).utf8))
      let faults = Self.faults(of: gate, in: try swiftSources(under: "Tests"))
      try #require(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }

    struct Planted: Sendable, CustomTestStringConvertible {
      let testDescription: String
      /// The checks of one-gate.json and its steps, as the JSON of each list.
      var checks = "[]"
      var steps = "[]"
      /// What `faults(of:in:)` says of it, each fault whole.
      let faults: [String]
    }

    /// The files of the target Planted, which the planted gates test: a test that waits by `patience` and one that waits long.
    private static let planted: [String: String] = [
      "Tests/Planted/S.swift":
        #"@Test func byPatience() async throws { try await until({ true }, awaiting: "planted") }"#,
      "Tests/Planted/L.swift": #"@Test func long() async throws { let within = patienceForLongWork }"#,
    ]

    @Test(arguments: [
      Planted(
        testDescription: "no swift-test at all", checks: "[]",
        faults: ["one-gate.json has no swift-test, which this test reads"]),
      Planted(
        testDescription: "a check without stops-after",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted runs tests and has no stops-after: write one of more than 240 seconds"
        ]),
      Planted(
        testDescription: "a check stopped after the limit of one test",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 240, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted is stopped after 240 seconds, and one test may last 240 (testLimitInMinutes of TestSupport): write a longer stops-after"
        ]),
      Planted(
        testDescription: "a check without stops-when-silent",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 300}]"#,
        faults: [
          "one-gate.json: planted runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that"
        ]),
      Planted(
        testDescription: "a run without a name and without either bound",
        checks: #"[{"swift-test": {"package": ".", "targets": ["Planted"]}}]"#,
        faults: [
          "one-gate.json: without a name runs tests and has no stops-after: write one of more than 240 seconds",
          "one-gate.json: without a name runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that",
        ]),
      Planted(
        testDescription: "tests that wait by patience, ended before the wait and the patience before it",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 300, "stops-when-silent": 239}]"#,
        faults: [
          "one-gate.json: planted is ended where no test began or ended for 239 seconds, and a test of it reaches Tests/Planted/S.swift:byPatience, which waits by patience (120 s): write stops-when-silent of at least 240, the wait and the patience that the steps before it may take"
        ]),
      Planted(
        testDescription: "tests that wait long, ended before the wait and the patience before it",
        steps:
          #"[{"step": "planted step", "swift-test": {"package": ".", "targets": ["Planted"]}, "stops-after": 300, "stops-when-silent": 359}]"#,
        faults: [
          "one-gate.json: planted step is ended where no test began or ended for 359 seconds, and a test of it reaches Tests/Planted/L.swift:long, which waits by patienceForLongWork or longerThanPatience (240 s): write stops-when-silent of at least 360, the wait and the patience that the steps before it may take"
        ]),
      Planted(
        testDescription: "a suite whose file is not there",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["Missing"]}, "stops-after": 300, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted names the suite Missing of Planted, and no file of Tests/Planted/Missing.swift is there: name the file as the suite"
        ]),
      Planted(
        testDescription: "bounds that hold, over each file of the target",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"]}, "stops-after": 300, "stops-when-silent": 360}]"#,
        faults: []),
      Planted(
        testDescription: "bounds that hold, over the suite that waits by patience",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 241, "stops-when-silent": 240}]"#,
        faults: []),
    ])
    func eachGateThatStopsATestBeforeItsWaitHasSaidSoIsRefused(_ planted: Planted) throws {
      let gate = try JSONDecoder().decode(
        Gate.self,
        from: Data(
          #"{"parts": [{"checks": \#(planted.checks), "steps": \#(planted.steps)}]}"#.utf8))
      #expect(Self.faults(of: gate, in: Self.planted) == planted.faults)
    }

    /// What keeps `gate` from stopping no test of the files under Tests before a wait that never ends has said so: each run of it
    /// that tests is stopped after more than the limit of one test, and ended where no test began or ended only above the longest
    /// wait that a test of it reaches, which `waits` and `longWaits` name.
    private static func faults(of gate: Gate, in sources: [String: String]) -> [String] {
      let runs = gate.parts.flatMap { $0.checks + $0.steps }.compactMap { run in
        run.tests.map {
          (name: run.step ?? run.check ?? "without a name", tests: $0, stopsAfter: run.stopsAfter,
            stopsWhenSilent: run.stopsWhenSilent)
        }
      }
      guard !runs.isEmpty else { return ["one-gate.json has no swift-test, which this test reads"] }
      let limit = testLimitInMinutes * 60
      let declarations = Declaration.each(in: sources)
      let waiting = Self.waiting(declarations)
      return runs.flatMap { run -> [String] in
        let name = run.name
        var faults: [String] = []
        if let bound = run.stopsAfter {
          if bound <= limit {
            faults.append(
              "one-gate.json: \(name) is stopped after \(bound) seconds, and one test may last \(limit) (testLimitInMinutes of TestSupport): write a longer stops-after"
            )
          }
        } else {
          faults.append(
            "one-gate.json: \(name) runs tests and has no stops-after: write one of more than \(limit) seconds")
        }
        guard let silence = run.stopsWhenSilent else {
          faults.append(
            "one-gate.json: \(name) runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that"
          )
          return faults
        }
        switch files(of: run.tests, named: name, among: Set(sources.keys)) {
        case .noFileOfASuite(let why):
          faults.append(why)
        case .files(let files):
          let reached = declarations.filter { files.contains($0.file) }.sorted { $0.name < $1.name }
          if let long = reached.first(where: { waiting.long.contains($0) }) {
            if silence < 2 * patienceInSeconds + patienceInSeconds {
              faults.append(
                "one-gate.json: \(name) is ended where no test began or ended for \(silence) seconds, and a test of it reaches \(long.file):\(long.name), which waits by patienceForLongWork or longerThanPatience (\(2 * patienceInSeconds) s): write stops-when-silent of at least \(2 * patienceInSeconds + patienceInSeconds), the wait and the patience that the steps before it may take"
              )
            }
          } else if let byPatience = reached.first(where: { waiting.byPatience.contains($0) }),
            silence < patienceInSeconds + patienceInSeconds
          {
            faults.append(
              "one-gate.json: \(name) is ended where no test began or ended for \(silence) seconds, and a test of it reaches \(byPatience.file):\(byPatience.name), which waits by patience (\(patienceInSeconds) s): write stops-when-silent of at least \(patienceInSeconds + patienceInSeconds), the wait and the patience that the steps before it may take"
            )
          }
        }
        return faults
      }
    }

    /// The files whose declarations the tests of a run reach, or why a suite it names has no file.
    private enum Reached {
      case files(Set<String>)
      case noFileOfASuite(String)
    }

    /// The files whose declarations the tests of a run reach, of the `tests` it names and by its `name`: those of each suite it
    /// names, `Tests/<target>/<Suite>.swift` in the first of its targets that has it, or of each of its targets where it names
    /// no suite.
    private static func files(
      of tests: Gate.Run.Tests, named name: String, among files: Set<String>
    ) -> Reached {
      if let suites = tests.suites {
        var ofSuites: Set<String> = []
        for suite in suites {
          let paths = tests.targets.map { "Tests/\($0)/\(suite).swift" }
          guard let file = paths.first(where: files.contains) else {
            return .noFileOfASuite(
              "one-gate.json: \(name) names the suite \(suite) of \(tests.targets.joined(separator: ", ")), and no file of \(paths.joined(separator: ", ")) is there: name the file as the suite"
            )
          }
          ofSuites.insert(file)
        }
        return .files(ofSuites)
      }
      return .files(files.filter { file in tests.targets.contains { file.hasPrefix("Tests/\($0)/") } })
    }

    /// The source of each Swift file under `folder`, by its path from the root of the package.
    private func swiftSources(under folder: String) throws -> [String: String] {
      guard
        let enumerator = FileManager.default.enumerator(
          atPath: packageRoot.appending(path: folder).path)
      else {
        throw TestSupportFailure(
          "swiftSources(under: \(folder)) got no enumerator for \(packageRoot.path): look whether the folder is there"
        )
      }
      var sources: [String: String] = [:]
      for case let file as String in enumerator where file.hasSuffix(".swift") {
        sources["\(folder)/\(file)"] = try text(of: "\(folder)/\(file)", in: packageRoot)
      }
      return sources
    }

    /// Of the declarations under Tests, those that wait by `patience` and those that wait long: a declaration that calls one of
    /// `waits` waits by `patience`, and one that calls a declaration that does; one that writes a name of `longWaits` waits long,
    /// and one that calls a declaration that does.
    private static func waiting(_ declarations: [Declaration]) -> (
      byPatience: Set<Declaration>, long: Set<Declaration>
    ) {
      let byName = Dictionary(grouping: declarations, by: \.name)
      let calls = declarations.map { declaration in
        let called = declaration.calledNames
        return (declaration, called, declaration.callees(of: called, byName: byName))
      }
      var byPatience = Set(calls.filter { !$0.1.isDisjoint(with: waits) }.map(\.0))
      var long = Set(declarations.filter { $0.writes(oneOf: longWaits) })
      var wentOn = true
      while wentOn {
        wentOn = false
        for (declaration, _, callees) in calls
        where !byPatience.contains(declaration) && !callees.isDisjoint(with: byPatience) {
          byPatience.insert(declaration)
          wentOn = true
        }
        for (declaration, _, callees) in calls
        where !long.contains(declaration) && !callees.isDisjoint(with: long) {
          long.insert(declaration)
          wentOn = true
        }
      }
      return (byPatience, long)
    }

    /// One that ends itself while its test still waits for it looks as one that a fault ended.
    @Test(arguments: [
      "OneSQLiteColumnChainChild", "OneSQLiteCrashChild", "OneSQLiteLetGoChild",
      "OneSQLiteMemoryChild", "OneSQLiteRefusingMemoryChild",
    ])
    func aProgramThatEndsItselfDoesSoAfterItsTestHasGivenItUp(_ program: String) throws {
      let file = "Sources/\(program)/main.swift"
      let alarms = try text(of: file, in: packageRoot).matches(of: #/(?m)^alarm\(([0-9]+)\)$/#)
      let seconds = try #require(
        alarms.count == 1 ? alarms.first.flatMap { Int($0.1) } : nil,
        "\(file) has \(alarms.count) lines alarm(n), wanted one, as a program whose test was killed would stay for good"
      )
      let limit = testLimitInMinutes * 60
      #expect(
        seconds > limit,
        "\(file) ends itself after \(seconds) seconds, and its test may wait for \(limit) (testLimitInMinutes of TestSupport): write alarm(n) with more, there and in the comment above it"
      )
    }
  }
#endif
