import Synchronization

/// The databases of this process whose end has begun, with why it stays open for each that does, for OneSQLiteTesting's `whyDatabasesStayOpen(at:)`:
/// no other place knows them once the program has let them go. A database that is open is not here, and one that has closed is taken out. So
/// there are never more than are being closed at that moment or stay open until the process ends, each of which holds its files too.
package final class EndsOfDatabases: Sendable {
  /// A database by the path that its open was given, and by the one that SQLite has for its file.
  struct Place: Sendable {
    let given: ExactText
    let own: ExactText

    init(given: String, own: String) { (self.given, self.own) = (ExactText(given), ExactText(own)) }
  }

  private struct State {
    /// By the order in which they began, which no two share.
    var ending: [UInt64: Place] = [:]
    var begun: UInt64 = 0
    /// In the order in which they ended.
    var staysOpen: [(place: Place, why: SQLiteReasonToKeepTheLog)] = []
    var waiting: [(ends: Set<UInt64>, continuation: CheckedContinuation<Void, Never>)] = []
  }

  // one-owner: synchronous-caller: the end of a database is begun in the deinit of its SQLiteDatabase and is over on the thread of its connection, and neither can await an owner
  private let state = Mutex(State())

  package static let ofThisProcess = EndsOfDatabases()

  /// Before the thread of its connection can be told to close, so that `isOver(_:as:)` comes after it.
  func begin(at place: Place) -> UInt64 {
    state.withLock { state in
      state.begun += 1
      state.ending[state.begun] = place
      return state.begun
    }
  }

  func isOver(_ number: UInt64, as end: EndOfAConnection) {
    let answered = state.withLock { state in
      guard let place = state.ending.removeValue(forKey: number) else {
        fatalError(
          "a fault of OneSQLite: the end \(number) of a database is over and had not begun, or was over before; look at Lane, which alone calls begin(at:) and isOver(_:as:), once each"
        )
      }
      if case .staysOpen(let why) = end { state.staysOpen.append((place, why)) }
      for i in state.waiting.indices { state.waiting[i].ends.remove(number) }
      let answered = state.waiting.filter(\.ends.isEmpty)
      state.waiting.removeAll(where: \.ends.isEmpty)
      return answered
    }
    for one in answered { one.continuation.resume() }
  }

  /// Of the databases at `path` whose end had begun as this was called, once each end is over: why those stay open that do.
  package func whyTheyStayOpen(at path: String) async -> [SQLiteReasonToKeepTheLog] {
    let isAsked = Self.isAt(path)
    await withCheckedContinuation { continuation in
      let nothingEnds = state.withLock { state in
        let ends = Set(state.ending.filter { isAsked($0.value) }.keys)
        if !ends.isEmpty { state.waiting.append((ends, continuation)) }
        return ends.isEmpty
      }
      if nothingEnds { continuation.resume() }
    }
    return state.withLock { $0.staysOpen.filter { isAsked($0.place) }.map(\.why) }
  }

  /// For a test: how many are kept here for `path`.
  func count(at path: String) -> Int {
    let isAsked = Self.isAt(path)
    return state.withLock {
      $0.ending.values.count(where: isAsked) + $0.staysOpen.count { isAsked($0.place) }
    }
  }

  /// `path` may be another spelling of the one that the open was given, as one through a link.
  private static func isAt(_ path: String) -> (Place) -> Bool {
    let asked = ExactText(path)
    let resolved = FileLayer.resolved(path).map { ExactText(FileLayer.text(of: $0)) }
    return { $0.given == asked || $0.own == asked || $0.own == resolved }
  }
}
