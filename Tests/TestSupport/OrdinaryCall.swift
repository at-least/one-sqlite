public import OneSQLite
public import Testing

/// The calls by which a program reads and writes all day, which a lost file and met damage refuse.
public enum OrdinaryCall: String, CaseIterable, Sendable, CustomTestStringConvertible {
  case read = "db.read"
  case readWithALimit = "db.read(within:)"
  case write = "db.write"
  case writeBeforeOthers = "db.write(turn: .beforeOrdinaryWritesThatWait)"
  case writeWithoutForeignKeys = "db.writeWithoutForeignKeys"
  public var testDescription: String { rawValue }

  /// The step of the error of a call that did not begin, and of one whose body ran.
  public var begin: SQLiteStep { isARead ? .beginRead : .beginWrite }
  public var end: SQLiteStep { isARead ? .endRead : .commit }
  public var isARead: Bool { self == .read || self == .readWithALimit }

  /// A body that writes takes its `tx` for the `SQLiteWriteTx` that it is.
  public func callAsFunction<T: Sendable>(
    _ db: SQLiteDatabase, _ body: @Sendable (SQLiteReadTx) throws -> T
  ) async throws -> T {
    switch self {
    case .read: try await db.read(body)
    case .readWithALimit: try await db.read(within: longerThanPatience, body)
    case .write: try await db.write { tx in try body(tx) }
    case .writeBeforeOthers:
      try await db.write(turn: .beforeOrdinaryWritesThatWait) { tx in try body(tx) }
    case .writeWithoutForeignKeys: try await db.writeWithoutForeignKeys { tx in try body(tx) }
    }
  }

  /// Whether the call ran its body, and what it threw.
  public func refusal(by db: SQLiteDatabase) async throws -> (RefusalOfACall, bodyRan: Bool) {
    let bodies = Counter()
    let refused = try await TestSupport.refusal { try await self(db) { _ in bodies.add() } }
    return (refused, bodies.now > 0)
  }
}
