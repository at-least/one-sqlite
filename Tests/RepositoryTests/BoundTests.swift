import Foundation
import TestSupport
import Testing

#if !os(iOS)
  /// A function or a type declared under Tests: from its first line to the brace that closes the one it opens, with its comments,
  /// its strings and its regular expressions left out and what its interpolations hold kept. By these the file of a suite is
  /// followed to what it calls, in its own target and in TestSupport, and each call followed on.
  private struct Declaration: Hashable {
    let file: String
    let name: String
    /// Whether `private` or `fileprivate` stands among the words before its keyword: then no other file calls it.
    let isPrivate: Bool
    let code: String
    /// `code` from the brace that opens the body: what stands before it runs in a caller of the function, if in anyone.
    let body: String
    /// Where its first line begins in its file, in characters: two of one name are told apart by it.
    let at: Int

    var target: String { file.split(separator: "/").prefix(2).joined(separator: "/") }

    /// Each one in `sources`, which are Swift files by their paths from the root of the package.
    static func each(in sources: [String: String]) -> [Declaration] {
      sources.sorted(by: { $0.key < $1.key }).flatMap { file, source in
        declarations(in: stripped(source), of: file)
      }
    }

    /// `source` as Swift runs it, each character in its place: a comment, a string and a regular expression are as many spaces
    /// there, a line feed stays, and what an interpolation `\(` … `)` of a string holds stays between the two, as it is code.
    /// A string of one line that holds a line feed ends there, as Swift's lexer ends it.
    static func stripped(_ source: String) -> [Character] {
      enum Reading {
        case interpolation(parens: Int)
        case lineComment
        case blockComment(nested: Int)
        case string(ofManyLines: Bool, hashes: Int)
        case regex(hashes: Int)
      }
      let characters = Array(source)
      var (kept, stack) = ([Character](), [Reading]())
      var i = 0
      func take(_ count: Int, as code: Bool) {
        let count = min(count, characters.count - i)
        for c in characters[i..<(i + count)] { kept.append(c == "\n" || code ? c : " ") }
        i += count
      }
      func two(_ a: Character, _ b: Character) -> Bool {
        i + 1 < characters.count && characters[i] == a && characters[i + 1] == b
      }
      func three(_ a: Character, at j: Int) -> Bool {
        j + 2 < characters.count && characters[j] == a && characters[j + 1] == a
          && characters[j + 2] == a
      }
      func marks(at j: Int) -> Int {
        var n = 0
        while j + n < characters.count, characters[j + n] == "#" { n += 1 }
        return n
      }
      /// Whether the `/` at `i` begins a regular expression of one line: Swift's lexer decides it by what stands before it, which
      /// is then neither an identifier, a literal, `)`, `]`, `}`, `!` nor `.`, nor a keyword unless an expression follows it; and
      /// by a `/` that ends it on the same line, which an operator has not.
      func beginsRegex() -> Bool {
        var j = i + 1
        while j < characters.count, characters[j] != "\n", characters[j] != "/" {
          j += characters[j] == "\\" ? 2 : 1
        }
        guard j < characters.count, characters[j] == "/" else { return false }
        var k = i - 1
        while k >= 0, kept[k] == " " || kept[k] == "\t" { k -= 1 }
        guard k >= 0, kept[k] != "\n" else { return true }
        let before = kept[k]
        if [")", "]", "}", "\"", "!", "."].contains(before) { return false }
        if before.isLetter || before.isNumber || before == "_" {
          return [
            "return", "try", "await", "in", "if", "guard", "while", "switch", "where", "case",
          ]
          .contains(word(in: kept, before: k + 1) ?? "")
        }
        return true
      }
      while i < characters.count {
        switch stack.last {
        case nil, .interpolation:
          if two("/", "/") {
            stack.append(.lineComment)
            take(2, as: false)
          } else if two("/", "*") {
            stack.append(.blockComment(nested: 1))
            take(2, as: false)
          } else if characters[i] == "/" && beginsRegex() {
            stack.append(.regex(hashes: 0))
            take(1, as: false)
          } else if characters[i] == "#" {
            let marks = marks(at: i)
            if i + marks < characters.count, characters[i + marks] == "\"" {
              let ofManyLines = three("\"", at: i + marks)
              stack.append(.string(ofManyLines: ofManyLines, hashes: marks))
              take(marks + (ofManyLines ? 3 : 1), as: false)
            } else if i + marks < characters.count, characters[i + marks] == "/" {
              stack.append(.regex(hashes: marks))
              take(marks + 1, as: false)
            } else {
              take(1, as: true)
            }
          } else if characters[i] == "\"" {
            let ofManyLines = three("\"", at: i)
            stack.append(.string(ofManyLines: ofManyLines, hashes: 0))
            take(ofManyLines ? 3 : 1, as: false)
          } else if characters[i] == "(", case .interpolation(parens: let parens)? = stack.last {
            stack[stack.count - 1] = .interpolation(parens: parens + 1)
            take(1, as: true)
          } else if characters[i] == ")", case .interpolation(parens: let parens)? = stack.last {
            if parens == 0 {
              stack.removeLast()
            } else {
              stack[stack.count - 1] = .interpolation(parens: parens - 1)
            }
            take(1, as: true)
          } else {
            take(1, as: true)
          }
        case .lineComment:
          if characters[i] == "\n" { stack.removeLast() }
          take(1, as: characters[i] == "\n")
        case .blockComment(let nested):
          if two("/", "*") {
            stack[stack.count - 1] = .blockComment(nested: nested + 1)
            take(2, as: false)
          } else if two("*", "/") {
            if nested == 1 {
              stack.removeLast()
            } else {
              stack[stack.count - 1] = .blockComment(nested: nested - 1)
            }
            take(2, as: false)
          } else {
            take(1, as: false)
          }
        case .string(let ofManyLines, let hashes):
          if characters[i] == "\\" {
            let marks = marks(at: i + 1)
            if marks == hashes, i + 1 + marks < characters.count, characters[i + 1 + marks] == "(" {
              stack.append(.interpolation(parens: 0))
              take(marks + 2, as: true)
            } else if marks == hashes, i + 2 + marks < characters.count {
              take(marks + 2, as: false)
            } else {
              take(1, as: false)
            }
          } else if ofManyLines {
            if three("\"", at: i), marks(at: i + 3) >= hashes {
              stack.removeLast()
              take(3 + hashes, as: false)
            } else {
              take(1, as: false)
            }
          } else if characters[i] == "\"", hashes == 0 || marks(at: i + 1) >= hashes {
            stack.removeLast()
            take(1 + hashes, as: false)
          } else if characters[i] == "\n" {
            stack.removeLast()
            take(1, as: true)
          } else {
            take(1, as: false)
          }
        case .regex(let hashes):
          if characters[i] == "\\" {
            take(2, as: false)
          } else if characters[i] == "/", hashes == 0 || marks(at: i + 1) >= hashes {
            stack.removeLast()
            take(1 + hashes, as: false)
          } else {
            take(1, as: false)
          }
        }
      }
      return kept
    }

    /// Whether `c` continues an identifier: a letter, a digit or `_`.
    private static func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

    /// The identifier that begins at `i`, with the index after it; nil where none begins there.
    private static func word(in text: [Character], at i: Int) -> (word: String, end: Int)? {
      guard i < text.count, text[i].isLetter || text[i] == "_" else { return nil }
      var end = i + 1
      while end < text.count, isWord(text[end]) { end += 1 }
      return (String(text[i..<end]), end)
    }

    /// The identifier that ends right before `i`, past the blanks between; nil where another character stands there.
    private static func word(in text: [Character], before i: Int) -> String? {
      var k = i - 1
      while k >= 0, text[k] == " " || text[k] == "\t" || text[k] == "\n" { k -= 1 }
      guard k >= 0, isWord(text[k]) else { return nil }
      var start = k
      while start > 0, isWord(text[start - 1]) { start -= 1 }
      return String(text[start...k])
    }

    private static func pastTabs(in text: [Character], from i: Int) -> Int {
      var j = i
      while j < text.count, text[j] == " " || text[j] == "\t" { j += 1 }
      return j
    }

    private static func pastBlanks(in text: [Character], from i: Int) -> Int {
      var j = i
      while j < text.count, text[j] == " " || text[j] == "\t" || text[j] == "\n" || text[j] == "\r"
      { j += 1 }
      return j
    }

    /// `i`, moved past the `)` that closes the `(` at it.
    private static func pastParen(in text: [Character], at i: Int) -> Int {
      var (depth, j) = (0, i)
      while j < text.count {
        if text[j] == "(" {
          depth += 1
        } else if text[j] == ")" {
          depth -= 1
          if depth == 0 { return j + 1 }
        }
        j += 1
      }
      return j
    }

    /// `i`, moved past the `>` that closes the `<` at it; nil where a `;`, `{` or `}` comes first or none closes it. The `>` of
    /// an arrow closes none.
    private static func pastGeneric(in text: [Character], from i: Int) -> Int? {
      var (depth, j) = (1, i + 1)
      while j < text.count, depth > 0 {
        switch text[j] {
        case "<": depth += 1
        case ">": depth -= 1
        case "-": if j + 1 < text.count, text[j + 1] == ">" { j += 1 }
        case ";", "{", "}": return nil
        default: break
        }
        j += 1
      }
      return depth == 0 ? j : nil
    }

    private static func lineAfter(_ i: Int, in text: [Character]) -> Int {
      var j = i
      while j < text.count, text[j] != "\n" { j += 1 }
      return min(j + 1, text.count)
    }

    /// The declarations that begin at the lines of `text`, which is `stripped(_:)` of a file: at a line start its attributes,
    /// each `@` and a name with its arguments in parentheses that may hold parentheses and line feeds, then the words before
    /// its keyword, each a modifier, and the keyword and its name. The body opens at the first `{` after the name that no `(`
    /// is open before, and a `}` there ends a declaration without a body, as a requirement of a protocol.
    private static func declarations(in text: [Character], of file: String) -> [Declaration] {
      let keywords: Set<String> = [
        "func", "struct", "class", "enum", "actor", "extension", "protocol",
      ]
      var (all, i) = ([Declaration](), 0)
      while i < text.count {
        var j = pastTabs(in: text, from: i)
        while j < text.count, text[j] == "@", let attribute = word(in: text, at: j + 1) {
          j = pastBlanks(in: text, from: attribute.end)
          if j < text.count, text[j] == "(" {
            j = pastBlanks(in: text, from: pastParen(in: text, at: j))
          }
        }
        var isPrivate = false
        var keyword: (word: String, at: Int)?
        while let next = word(in: text, at: j) {
          let after = word(in: text, at: pastTabs(in: text, from: next.end))
          // `class func` and `class var`: `class` is a modifier, and the keyword comes after it
          if keywords.contains(next.word),
            next.word != "class" || !["func", "var", "let"].contains(after?.word ?? "")
          {
            keyword = (next.word, j)
            j = pastTabs(in: text, from: next.end)
            break
          }
          isPrivate = isPrivate || next.word == "private" || next.word == "fileprivate"
          j = pastTabs(in: text, from: next.end)
        }
        guard let keyword, let named = word(in: text, at: j) else {
          i = lineAfter(i, in: text)
          continue
        }
        var (k, parens) = (named.end, 0)
        var opens: Int?
        search: while k < text.count {
          switch text[k] {
          case "(": parens += 1
          case ")": parens -= 1
          case "{" where parens == 0:
            opens = k
            break search
          case "}" where parens == 0: break search
          default: break
          }
          k += 1
        }
        var (code, body) = (String(text[i..<k]), "")
        if let opens {
          var (depth, end) = (0, opens)
          while end < text.count {
            if text[end] == "{" {
              depth += 1
            } else if text[end] == "}" {
              depth -= 1
              if depth == 0 { break }
            }
            end += 1
          }
          let last = min(end, text.count - 1)
          (code, body) = (String(text[i...last]), String(text[opens...last]))
        }
        all.append(
          Declaration(
            file: file, name: named.word, isPrivate: isPrivate, code: code, body: body, at: i))
        i = lineAfter(keyword.at, in: text)
      }
      return all
    }

    /// Words after which a brace opens the body of a condition, a loop, a type or a pattern, and not a closure that trails a call.
    private static let wordsBeforeABody: Set<String> = [
      "if", "guard", "while", "switch", "for", "in", "where", "let", "var", "struct", "class",
      "enum",
      "extension", "actor", "protocol",
    ]

    /// Words before which a brace opens no closure of a call.
    private static let noCallBeforeBrace: Set<String> = [
      "else", "do", "catch", "defer", "repeat", "return", "get", "set", "didSet", "willSet", "init",
      "self", "Self", "super",
    ]

    /// The names this calls: before `(`, before `<…>(`, and before the `{` that trails the call as its closure.
    var calledNames: Set<String> {
      let text = Array(body)
      var (names, i) = (Set<String>(), 0)
      while i < text.count {
        if let (name, end) = Self.word(in: text, at: i), i == 0 || !Self.isWord(text[i - 1]) {
          let j = Self.pastBlanks(in: text, from: end)
          if j < text.count {
            switch text[j] {
            case "(": names.insert(name)
            case "<":
              if let after = Self.pastGeneric(in: text, from: j) {
                let k = Self.pastBlanks(in: text, from: after)
                if k < text.count, text[k] == "(" || text[k] == "{" { names.insert(name) }
              }
            case "{":
              if !Self.noCallBeforeBrace.contains(name),
                !Self.wordsBeforeABody.contains(Self.word(in: text, before: i) ?? "")
              {
                names.insert(name)
              }
            default: break
            }
          }
          i = end
        } else {
          i += 1
        }
      }
      return names
    }

    func callees(of called: Set<String>, byName: [String: [Declaration]]) -> Set<Declaration> {
      Set(
        called.flatMap { name in
          (byName[name] ?? []).filter {
            $0.file == file
              || (!$0.isPrivate && ($0.target == target || $0.target == "Tests/TestSupport"))
          }
        })
    }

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

    struct PlantedGate: Sendable, CustomTestStringConvertible {
      let testDescription: String
      /// The checks of one-gate.json and its steps, as the JSON of each list.
      var checks = "[]"
      var steps = "[]"
      /// What `faults(of:in:)` says of it, each fault whole.
      let faults: [String]
    }

    /// The files of the target Planted, which the planted gates test: a test that waits by `patience` and one that waits long.
    private static let filesOfPlanted: [String: String] = [
      "Tests/Planted/S.swift":
        #"@Test func byPatience() async throws { try await until({ true }, awaiting: "planted") }"#,
      "Tests/Planted/L.swift":
        #"@Test func long() async throws { let within = patienceForLongWork }"#,
    ]

    @Test(arguments: [
      PlantedGate(
        testDescription: "no swift-test at all", checks: "[]",
        faults: ["one-gate.json has no swift-test, which this test reads"]),
      PlantedGate(
        testDescription: "a check without stops-after",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted runs tests and has no stops-after: write one of more than 240 seconds"
        ]),
      PlantedGate(
        testDescription: "a check stopped after the limit of one test",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 240, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted is stopped after 240 seconds, and one test may last 240 (testLimitInMinutes of TestSupport): write a longer stops-after"
        ]),
      PlantedGate(
        testDescription: "a check without stops-when-silent",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 300}]"#,
        faults: [
          "one-gate.json: planted runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that"
        ]),
      PlantedGate(
        testDescription: "a run without a name and without either bound",
        checks: #"[{"swift-test": {"package": ".", "targets": ["Planted"]}}]"#,
        faults: [
          "one-gate.json: without a name runs tests and has no stops-after: write one of more than 240 seconds",
          "one-gate.json: without a name runs tests and has no stops-when-silent: write one above the longest wait that a test of it makes by TestSupport, which this test names where it is under that",
        ]),
      PlantedGate(
        testDescription:
          "tests that wait by patience, ended before the wait and the patience before it",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 300, "stops-when-silent": 239}]"#,
        faults: [
          "one-gate.json: planted is ended where no test began or ended for 239 seconds, and a test of it reaches Tests/Planted/S.swift:byPatience, which waits by patience (120 s): write stops-when-silent of at least 240, the wait and the patience that the steps before it may take"
        ]),
      PlantedGate(
        testDescription: "tests that wait long, ended before the wait and the patience before it",
        steps:
          #"[{"step": "planted step", "swift-test": {"package": ".", "targets": ["Planted"]}, "stops-after": 300, "stops-when-silent": 359}]"#,
        faults: [
          "one-gate.json: planted step is ended where no test began or ended for 359 seconds, and a test of it reaches Tests/Planted/L.swift:long, which waits by patienceForLongWork or longerThanPatience (240 s): write stops-when-silent of at least 360, the wait and the patience that the steps before it may take"
        ]),
      PlantedGate(
        testDescription: "a suite whose file is not there",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["Missing"]}, "stops-after": 300, "stops-when-silent": 360}]"#,
        faults: [
          "one-gate.json: planted names the suite Missing of Planted, and no file of Tests/Planted/Missing.swift is there: name the file as the suite"
        ]),
      PlantedGate(
        testDescription: "bounds that hold, over each file of the target",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"]}, "stops-after": 300, "stops-when-silent": 360}]"#,
        faults: []),
      PlantedGate(
        testDescription: "bounds that hold, over the suite that waits by patience",
        checks:
          #"[{"check": "planted", "swift-test": {"package": ".", "targets": ["Planted"], "suites": ["S"]}, "stops-after": 241, "stops-when-silent": 240}]"#,
        faults: []),
    ])
    func eachGateThatStopsATestBeforeItsWaitHasSaidSoIsRefused(_ planted: PlantedGate) throws {
      let gate = try JSONDecoder().decode(
        Gate.self,
        from: Data(
          #"{"parts": [{"checks": \#(planted.checks), "steps": \#(planted.steps)}]}"#.utf8))
      #expect(Self.faults(of: gate, in: Self.filesOfPlanted) == planted.faults)
    }

    struct PlantedSources: Sendable, CustomTestStringConvertible {
      let testDescription: String
      let sources: [String: String]
      /// What each declaration waits, a line for each as `waitingOf(_:)` writes them.
      let waits: [String]
    }

    /// A line for each declaration of `sources`, by file and by place in it, saying what it reaches: `waits long`, `waits by
    /// patience` or `does not wait`, as `waiting(_:)` finds them, and long before by patience where it is both.
    private static func waitingOf(_ sources: [String: String]) -> [String] {
      let declarations = Declaration.each(in: sources).sorted {
        ($0.file, $0.at) < ($1.file, $1.at)
      }
      let waiting = Self.waiting(declarations)
      return declarations.map { declaration in
        let how =
          waiting.long.contains(declaration)
          ? "waits long"
          : waiting.byPatience.contains(declaration) ? "waits by patience" : "does not wait"
        return "\(declaration.file):\(declaration.name) \(how)"
      }
    }

    @Test(arguments: [
      PlantedSources(
        testDescription: "a suite and a test whose attributes nest parentheses",
        sources: [
          "Tests/Planted/S.swift": """
          @Suite(.timeLimit(.minutes(testLimitInMinutes))) struct S {
            @Test(arguments: [1, 2].map(\\.description)) func f() async throws {
              try await until({ true }, awaiting: "planted")
            }
            @Test func g() {}
          }
          """
        ],
        waits: [
          "Tests/Planted/S.swift:S waits by patience",
          "Tests/Planted/S.swift:f waits by patience",
          "Tests/Planted/S.swift:g does not wait",
        ]),
      PlantedSources(
        testDescription:
          "a helper that waits, called by a closure that trails the call, by its generic arguments, or with a closure of its own as the default",
        sources: [
          "Tests/Planted/S.swift": """
          func withFiles<T>(_ body: (URL) async throws -> T) async throws -> T {
            try await until({ true }, awaiting: "planted")
            return try await body(URL(filePath: "/"))
          }
          func withDefault(_ body: () -> Void = {}) async throws {
            try await until({ true }, awaiting: "planted")
          }
          @Test func trailing() async throws { try await withFiles { _ in } }
          @Test func generic() async throws { _ = try await withFiles<Int> { _ in 1 } }
          @Test func byDefault() async throws { try await withDefault() }
          @Test func nowhere() async throws {}
          """
        ],
        waits: [
          "Tests/Planted/S.swift:withFiles waits by patience",
          "Tests/Planted/S.swift:withDefault waits by patience",
          "Tests/Planted/S.swift:trailing waits by patience",
          "Tests/Planted/S.swift:generic waits by patience",
          "Tests/Planted/S.swift:byDefault waits by patience",
          "Tests/Planted/S.swift:nowhere does not wait",
        ]),
      PlantedSources(
        testDescription:
          "a wait in an interpolation, after an extended string with quotes and a brace, after comments that nest, and after a regular expression with quotes",
        sources: [
          "Tests/Planted/S.swift": ##"""
          @Test func inAnInterpolation() async throws {
            print("\(try await until({ true }, awaiting: "planted"))")
          }
          @Test func afterAnInterpolationThatHoldsAStringAndParentheses() async throws {
            print("\(f("x"))"); try await until({ true }, awaiting: "planted")
          }
          @Test func afterAStringAndComments() async throws {
            let said = #"say "hello}""#
            let raw = ##"x "# y"##
            let many = #"""
              "}"
              """#
            /* /* } */ */ try await until({ true }, awaiting: "planted") /* } */
          }
          @Test func afterARegularExpression() async throws {
            if line.wholeMatch(of: /<a name="([^"]+)"><\/a>/) != nil {
              names.append("x")
            }
            try await until({ true }, awaiting: "planted")
          }
          """##
        ],
        waits: [
          "Tests/Planted/S.swift:inAnInterpolation waits by patience",
          "Tests/Planted/S.swift:afterAnInterpolationThatHoldsAStringAndParentheses waits by patience",
          "Tests/Planted/S.swift:afterAStringAndComments waits by patience",
          "Tests/Planted/S.swift:afterARegularExpression waits by patience",
        ]),
      PlantedSources(
        testDescription: "what a string of many lines holds is no declaration",
        sources: [
          "Tests/Planted/S.swift": #"""
          let ending = """
            func end(_ db: Int) async -> Never { fatalError() }
          """
          @Test func afterTheString() async throws {}
          """#
        ],
        waits: ["Tests/Planted/S.swift:afterTheString does not wait"]),
      PlantedSources(
        testDescription:
          "a wait reached through TestSupport and through a declaration of the file, and one kept to its file by private or fileprivate",
        sources: [
          "Tests/TestSupport/Support.swift": """
          public func waitsByPatience() async throws { try await until({ true }, awaiting: "planted") }
          private func secretly() async throws { try await until({ true }, awaiting: "planted") }
          """,
          "Tests/Planted/A.swift": """
          @Test func throughTestSupport() async throws { try await waitsByPatience() }
          @Test func stepOne() async throws { try await stepTwo() }
          func stepTwo() async throws { try await until({ true }, awaiting: "planted") }
          fileprivate func atHome() async throws { try await until({ true }, awaiting: "planted") }
          @Test func fromHome() async throws { try await atHome() }
          @Test func fromOutside() async throws { try await secretly() }
          """,
          "Tests/Planted/B.swift": """
          @Test func fromAnotherFile() async throws { try await atHome() }
          """,
        ],
        waits: [
          "Tests/Planted/A.swift:throughTestSupport waits by patience",
          "Tests/Planted/A.swift:stepOne waits by patience",
          "Tests/Planted/A.swift:stepTwo waits by patience",
          "Tests/Planted/A.swift:atHome waits by patience",
          "Tests/Planted/A.swift:fromHome waits by patience",
          "Tests/Planted/A.swift:fromOutside does not wait",
          "Tests/Planted/B.swift:fromAnotherFile does not wait",
          "Tests/TestSupport/Support.swift:waitsByPatience waits by patience",
          "Tests/TestSupport/Support.swift:secretly waits by patience",
        ]),
      PlantedSources(
        testDescription: "a wait long, reached through the init of a struct",
        sources: [
          "Tests/Planted/S.swift": """
          struct Measured {
            init(_ call: String) async throws { _ = patienceForLongWork }
          }
          @Test func measured() async throws { _ = try await Measured("rows") }
          """
        ],
        waits: [
          "Tests/Planted/S.swift:Measured waits long",
          "Tests/Planted/S.swift:measured waits long",
        ]),
      PlantedSources(
        testDescription:
          "a type that a signature names is no call, and one that a body makes is reached",
        sources: [
          "Tests/Planted/S.swift": """
          struct Shape {
            func hold(_ happened: () -> Bool, awaiting event: String) async throws {
              try await until(happened, awaiting: event)
            }
          }
          func drawn(_ shape: Shape) -> Shape { shape }
          @Test func bySignatureAndBody() async throws { _ = drawn(Shape()) }
          """
        ],
        waits: [
          "Tests/Planted/S.swift:Shape waits by patience",
          "Tests/Planted/S.swift:hold waits by patience",
          "Tests/Planted/S.swift:drawn does not wait",
          "Tests/Planted/S.swift:bySignatureAndBody waits by patience",
        ]),
      PlantedSources(
        testDescription: "a requirement of a protocol, which has no body",
        sources: [
          "Tests/Planted/S.swift": """
          protocol P {
            func requirement() async throws -> Int
          }
          @Test func afterTheProtocol() async throws { try await until({ true }, awaiting: "planted") }
          """
        ],
        waits: [
          "Tests/Planted/S.swift:P does not wait",
          "Tests/Planted/S.swift:requirement does not wait",
          "Tests/Planted/S.swift:afterTheProtocol waits by patience",
        ]),
      PlantedSources(
        testDescription:
          "a brace that opens the body of a condition, a loop or an accessor is no closure that trails a call",
        sources: [
          "Tests/Planted/S.swift": """
          func items() async throws -> Bool {
            try await until({ true }, awaiting: "planted")
            return true
          }
          func get() async throws { try await until({ true }, awaiting: "planted") }
          struct Holder {
            var value: Int {
              get { 1 }
              set { }
            }
          }
          @Test func byConditionOnly() async throws {
            if items { }
            for x in items { }
            while items { break }
            switch items { default: break }
            guard items else { }
          }
          """
        ],
        waits: [
          "Tests/Planted/S.swift:items waits by patience",
          "Tests/Planted/S.swift:get waits by patience",
          "Tests/Planted/S.swift:Holder does not wait",
          "Tests/Planted/S.swift:byConditionOnly does not wait",
        ]),
    ])
    func eachWayToAWaitIsFollowed(_ planted: PlantedSources) {
      #expect(Self.waitingOf(planted.sources) == planted.waits)
    }

    private func declarationsUnderTests() throws -> [Declaration] {
      Declaration.each(in: try swiftSources(under: "Tests"))
    }

    @Test func aDeclarationIsReadThoughItsAttributesNestParentheses() throws {
      let declarations = try declarationsUnderTests()
      for (file, name) in [
        ("Tests/OneSQLiteAcceptanceTests/CompileTests.swift", "aPlantedMistakeDoesNotBuild"),
        (
          "Tests/OneSQLiteAcceptanceTests/WriteCopyTests.swift",
          "aCopyOfADatabaseFarLargerThanItsMemoryIsWritten"
        ),
        ("Tests/OneSQLiteAcceptanceTests/ForEachRowTests.swift", "ForEachRowMemoryTests"),
      ] {
        #expect(
          declarations.contains { $0.file == file && $0.name == name },
          "\(file) declares \(name) after attributes that nest parentheses, and it is read")
      }
    }

    @Test func whatAStringOfManyLinesHoldsIsNoDeclaration() throws {
      let declarations = try declarationsUnderTests()
      #expect(
        !declarations.contains {
          $0.file == "Tests/OneSQLiteAcceptanceTests/ReadmeTests.swift" && $0.name == "end"
        },
        "ReadmeTests.swift writes `func end` inside a string of many lines, and that declares nothing"
      )
    }

    @Test func theCodeOfADeclarationRunsToItsClosingBrace() throws {
      let all = try #require(
        try declarationsUnderTests().first {
          $0.file == "Tests/TestSupport/ReadmeHeading.swift" && $0.name == "all"
        })
      #expect(
        all.code.contains("return headings"),
        "ReadmeHeading.all(in:) ends with `return headings` after a regular expression that holds quotes, and its code has it"
      )
    }

    @Test func aCallIsReadThoughAClosureTrailsIt() throws {
      let waitOffPool = try #require(
        try declarationsUnderTests().first {
          $0.file == "Tests/TestSupport/Support.swift" && $0.name == "waitOffPool"
        })
      #expect(
        waitOffPool.calledNames.contains("onAThreadOfItsOwn"),
        "waitOffPool(in:) calls onAThreadOfItsOwn by a closure that trails the call")
    }

    @Test func aWaitLongIsFollowedThroughTheInitOfAType() throws {
      let declarations = try declarationsUnderTests()
      let copy = try #require(
        declarations.first {
          $0.file == "Tests/OneSQLiteAcceptanceTests/WriteCopyTests.swift"
            && $0.name == "aCopyOfADatabaseFarLargerThanItsMemoryIsWritten"
        })
      #expect(
        Self.waiting(declarations).long.contains(copy),
        "aCopyOfADatabaseFarLargerThanItsMemoryIsWritten makes a MeasuredRead, whose init waits by patienceForLongWork"
      )
    }

    /// What keeps `gate` from stopping no test of the files under Tests before a wait that never ends has said so: each run of it
    /// that tests is stopped after more than the limit of one test, and ended where no test began or ended only above the longest
    /// wait that a test of it reaches, which `waits` and `longWaits` name.
    private static func faults(of gate: Gate, in sources: [String: String]) -> [String] {
      let runs = gate.parts.flatMap { $0.checks + $0.steps }.compactMap { run in
        run.tests.map {
          (
            name: run.step ?? run.check ?? "without a name", tests: $0, stopsAfter: run.stopsAfter,
            stopsWhenSilent: run.stopsWhenSilent
          )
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
            "one-gate.json: \(name) runs tests and has no stops-after: write one of more than \(limit) seconds"
          )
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
      return .files(
        files.filter { file in tests.targets.contains { file.hasPrefix("Tests/\($0)/") } })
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
