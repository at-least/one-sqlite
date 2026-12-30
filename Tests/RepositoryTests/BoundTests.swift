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

    /// Each one in `files`, which are paths from the root of the package.
    static func each(in files: [String]) throws -> [Declaration] {
      // a line that begins a declaration: its indentation, its attributes, its modifiers, the keyword and the name
      let pattern =
        #/(?m)^([ \t]*)((?:@[\w.]+(?:\([^()\n]*\))?[ \t]*)*(?:(?:public|private|fileprivate|internal|final|static|override|indirect|mutating|nonisolated|isolated)[ \t]+)*(?:func|struct|class|enum|actor|extension|protocol)[ \t]+([A-Za-z_][A-Za-z0-9_]*))/#
      var all: [Declaration] = []
      for file in files {
        let whole = try text(of: file, in: packageRoot)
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
              file: file, name: String(found.3),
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
      let runs = gate.parts.flatMap { $0.checks + $0.steps }.filter { $0.tests != nil }
      try #require(!runs.isEmpty, "one-gate.json has no swift-test, which this test reads")
      let limit = testLimitInMinutes * 60
      let declarations = try Declaration.each(in: swiftFiles(under: "Tests"))
      let waiting = Self.waiting(declarations)
      for run in runs {
        let name = run.step ?? run.check ?? "without a name"
        let bound = try #require(
          run.stopsAfter,
          "one-gate.json: \(name) runs tests and has no stops-after: write one of more than \(limit) seconds"
        )
        #expect(
          bound > limit,
          "one-gate.json: \(name) is stopped after \(bound) seconds, and one test may last \(limit) (testLimitInMinutes of TestSupport): write a longer stops-after"
        )
        let silence = try #require(
          run.stopsWhenSilent,
          "one-gate.json: \(name) runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that"
        )
        let files = try files(of: run, declarations: declarations)
        let reached = declarations.filter { files.contains($0.file) }.sorted { $0.name < $1.name }
        if let long = reached.first(where: { waiting.long.contains($0) }) {
          #expect(
            silence >= 2 * patienceInSeconds + patienceInSeconds,
            "one-gate.json: \(name) is ended where no test began or ended for \(silence) seconds, and a test of it reaches \(long.file): \(long.name), which waits by patienceForLongWork or longerThanPatience (\(2 * patienceInSeconds) s): write stops-when-silent of at least \(2 * patienceInSeconds + patienceInSeconds), the wait and the patience that the steps before it may take"
          )
        } else if let byPatience = reached.first(where: { waiting.byPatience.contains($0) }) {
          #expect(
            silence >= patienceInSeconds + patienceInSeconds,
            "one-gate.json: \(name) is ended where no test began or ended for \(silence) seconds, and a test of it reaches \(byPatience.file): \(byPatience.name), which waits by patience (\(patienceInSeconds) s): write stops-when-silent of at least \(patienceInSeconds + patienceInSeconds), the wait and the patience that the steps before it may take"
          )
        }
      }
    }

    /// The files whose declarations the tests of `run` reach: those of each suite it names, `Tests/<target>/<Suite>.swift` in the
    /// first of its targets that has it, or of each of its targets where it names no suite.
    private func files(of run: Gate.Run, declarations: [Declaration]) throws -> Set<String> {
      let name = run.step ?? run.check ?? "without a name"
      let tests = try #require(run.tests, "one-gate.json: \(name) has a swift-test")
      if let suites = tests.suites {
        return Set(
          try suites.map { suite in
            let file = tests.targets.map { "Tests/\($0)/\(suite).swift" }.first {
              FileManager.default.fileExists(atPath: packageRoot.appending(path: $0).path)
            }
            return try #require(
              file,
              "one-gate.json: \(name) names the suite \(suite) of \(tests.targets), and no file Tests/<target>/\(suite).swift is there: name the file as the suite"
            )
          })
      }
      return Set(
        declarations.map(\.file).filter { file in
          tests.targets.contains { file.hasPrefix("Tests/\($0)/") }
        })
    }

    /// The paths from the root of the package of each Swift file under `folder`, which is one too.
    private func swiftFiles(under folder: String) throws -> [String] {
      guard
        let enumerator = FileManager.default.enumerator(
          atPath: packageRoot.appending(path: folder).path)
      else {
        throw TestSupportFailure(
          "swiftFiles(under: \(folder)) got no enumerator for \(packageRoot.path): look whether the folder is there"
        )
      }
      return enumerator.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map {
        "\(folder)/\($0)"
      }
      .sorted()
    }

    /// Of the declarations under Tests, those that wait by `patience` and those that wait long: a declaration that calls one of
    /// `waits` waits by `patience`, and one that calls a declaration that does; one that writes a name of `longWaits` waits long,
    /// and one that calls a declaration that does.
    private static func waiting(_ declarations: [Declaration]) -> (
      byPatience: Set<Declaration>, long: Set<Declaration>
    ) {
      let byName = Dictionary(grouping: declarations, by: \.name)
      // each declaration with the names it calls and what they are among the declarations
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
