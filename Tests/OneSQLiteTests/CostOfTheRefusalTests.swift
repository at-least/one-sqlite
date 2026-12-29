import CSQLite
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import OneSQLite

/// What the refusal of `read` and `write` by lost files costs: one look for a call whose body ran, a second one where it then checked the foreign keys, nothing for one that is refused by memory, and
/// no statement in either. And at which moments it refuses a call that has begun.
@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct CostOfTheRefusalTests {
  /// The statements that SQLite begins to run on `db`, on any connection of it, BEGIN and COMMIT too.
  private static func noteStatements(of db: SQLiteDatabase, in ran: Events) async {
    let noting = Mutex<Set<ObjectIdentifier>>([])
    let context = UInt(bitPattern: unsafe Unmanaged.passUnretained(ran).toOpaque())
    for lane in [db.writer, db.readers] {
      _ = await db.onEachConnection(of: lane) { connection -> Void? in
        guard noting.withLock({ $0.insert(ObjectIdentifier(connection)).inserted }) else {
          return nil
        }
        unsafe connection.trace(
          events: UInt32(SQLITE_TRACE_STMT),
          callback: { _, context, _, sql in
            guard let context = unsafe context, let sql = unsafe sql else { return 0 }
            let ran = unsafe Unmanaged<Events>.fromOpaque(context).takeUnretainedValue()
            let text = unsafe String(cString: sql.assumingMemoryBound(to: CChar.self))
            // SQLite's note of a statement inside another one, as of the PRAGMA behind a table-valued function
            if !text.hasPrefix("--") { ran.add(text) }
            return 0
          }, context: UnsafeMutableRawPointer(bitPattern: context))
        return ()
      }
    }
  }

  /// What `call` ran and how often it looked. The database is let go of whole before the notes are.
  private static func cost(
    of call: OrdinaryCall, by db: SQLiteDatabase, noting ran: Events,
    _ body: @Sendable (SQLiteReadTx) throws -> Void
  ) async throws -> (refused: RefusalOfACall, statements: [String], looks: UInt64) {
    let (statementsBefore, looksBefore) = (ran.list.count, db.losses.looksAnswered)
    let refused = try await refusal { try await call(db, body) }
    return (
      refused, Array(ran.list.dropFirst(statementsBefore)),
      db.losses.looksAnswered - looksBefore
    )
  }

  @Test(arguments: OrdinaryCall.allCases)
  func aCallMakesOneLookAndOneThatIsRefusedByMemoryMakesNoneAndNeitherRunsAStatementForIt(
    _ call: OrdinaryCall
  ) async throws {
    try await withScratch { folder in
      let db = try await freshDatabase(folder)
      let path = try realPath(folder) + "/test.db"
      let ran = Events()
      await Self.noteStatements(of: db, in: ran)
      let select = "SELECT \"x\" FROM \"t\""
      let whole = try await Self.cost(of: call, by: db, noting: ran) { tx in
        let _: [Int64] = try tx.values(SQL(trusted: select))
      }
      #expect(whole.refused == .none)
      #expect(
        whole.looks == (call == .writeWithoutForeignKeys ? 2 : 1), "after its check once more")
      let ofTheCall: [String] =
        switch call {
        // the PRAGMA is the read that takes the snapshot
        case .read, .readWithALimit: ["BEGIN DEFERRED", "PRAGMA schema_version", select, "COMMIT"]
        case .write, .writeBeforeOthers: ["BEGIN IMMEDIATE", select, "COMMIT"]
        case .writeWithoutForeignKeys:
          [
            "PRAGMA foreign_keys = OFF", "PRAGMA foreign_keys", "BEGIN IMMEDIATE", select,
            "SELECT … pragma_foreign_key_check", "COMMIT", "PRAGMA foreign_keys = ON",
            "PRAGMA foreign_keys",
          ]
        }
      #expect(
        whole.statements.map {
          $0.contains("FROM pragma_foreign_key_check") ? "SELECT … pragma_foreign_key_check" : $0
        } == ofTheCall, "none is for the look")

      let losing = try await Self.cost(of: call, by: db, noting: ran) { _ in
        try FileManager.default.removeItem(atPath: path)
      }
      #expect(losing.refused == .byALoss(call.end))
      #expect(losing.looks == 1)
      #expect(
        !losing.statements.contains { $0.contains("foreign_key_check") },
        "no row is read once the loss is known")

      let refused = try await Self.cost(of: call, by: db, noting: ran) { _ in }
      #expect(refused.refused == .byALoss(call.begin))
      #expect(refused.looks == 0)
      #expect(refused.statements == [], "no transaction begins, and no file is asked for")
      await db.closeGivingUpLostFiles()
      withExtendedLifetime(ran) {}
    }
  }

  @Test func aWriteThatWaitsBehindAnotherOneAsALossIsFoundBeginsNoTransaction() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let path = try realPath(folder) + "/test.db"
        let ran = Events()
        await Self.noteStatements(of: db, in: ran)
        let first = try await holds.theWriter(of: db)
        let bodies = Counter()
        let order = CallOrder()
        let behind = holds.task(executorPreference: order) {
          try await db.write { _ in bodies.add() }
        }
        await order.allCalled()
        try FileManager.default.removeItem(atPath: path)
        #expect(try await refusal { try await db.read { _ in } } == .byALoss(.endRead))
        try await first.end()
        #expect(try await refusal { try await behind.value } == .byALoss(.beginWrite))
        #expect(bodies.now == 0)
        #expect(ran.list.filter { $0 == "BEGIN IMMEDIATE" }.count == 1, "that of the first alone")
        await db.closeGivingUpLostFiles()
        withExtendedLifetime(ran) {}
      }
    }
  }

  /// What is met after the last try of BEGIN has no wait to end any more: the look before the body is what refuses it.
  @Test func aLossThatIsFoundWhileBeginRunsKeepsTheBodyFromRunning() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let db = try await freshDatabase(folder)
        let path = try realPath(folder) + "/test.db"
        let latch = holds.latch()
        let context = UInt(bitPattern: unsafe Unmanaged.passUnretained(latch).toOpaque())
        await db.writer.afterTheCalls { connection in
          unsafe connection.trace(
            events: UInt32(SQLITE_TRACE_STMT),
            callback: { _, context, _, sql in
              guard let context = unsafe context, let sql = unsafe sql,
                unsafe String(cString: sql.assumingMemoryBound(to: CChar.self)) == "BEGIN IMMEDIATE"
              else { return 0 }
              // it throws where the test has ended without a release: the write then goes on
              try? unsafe Unmanaged<Latch>.fromOpaque(context).takeUnretainedValue().hold()
              return 0
            }, context: UnsafeMutableRawPointer(bitPattern: context))
        }
        let bodies = Counter()
        let write = holds.task { try await db.write { _ in bodies.add() } }
        try await latch.waitEntered()
        try FileManager.default.removeItem(atPath: path)
        #expect(try await refusal { try await db.read { _ in } } == .byALoss(.endRead))
        latch.release()
        #expect(try await refusal { try await write.value } == .byALoss(.beginWrite))
        #expect(bodies.now == 0)
        await db.closeGivingUpLostFiles()
      }
    }
  }
  /// What the trace of a connection deletes as the check of the foreign keys begins.
  private final class FileToDelete: Sendable {
    let path: String
    init(_ path: String) { self.path = path }
  }

  /// The check reads each row that has a reference, so it can take long: the look at the end of the body is an old one by its end.
  @Test(arguments: [true, false])
  func aLossWhileTheForeignKeysAreCheckedKeepsNothing(_ isAReferenceBroken: Bool) async throws {
    try await withScratch { folder in
      let db = try await family(folder)
      let file = FileToDelete(try realPath(folder) + "/test.db")
      let context = UInt(bitPattern: unsafe Unmanaged.passUnretained(file).toOpaque())
      await db.writer.afterTheCalls { connection in
        unsafe connection.trace(
          events: UInt32(SQLITE_TRACE_STMT),
          callback: { _, context, _, sql in
            guard let context = unsafe context, let sql = unsafe sql,
              unsafe String(cString: sql.assumingMemoryBound(to: CChar.self))
                .contains("FROM pragma_foreign_key_check")
            else { return 0 }
            _ = unsafe unlink(
              Unmanaged<FileToDelete>.fromOpaque(context).takeUnretainedValue().path)
            return 0
          }, context: UnsafeMutableRawPointer(bitPattern: context))
      }
      let refused = try await refusal {
        try await db.writeWithoutForeignKeys { tx in
          try tx.execute(
            "INSERT INTO \"children\" (\"id\", \"parent\") VALUES (11, \(isAReferenceBroken ? 2 : 1))"
          )
        }
      }
      #expect(refused == .byALoss(.commit))
      let ids: [Int64] = try await db.readToRescueRowsByTheWriter { tx in
        try tx.values("SELECT \"id\" FROM \"children\"")
      }
      #expect(ids == [10])
      await db.closeGivingUpLostFiles()
      withExtendedLifetime(file) {}
    }
  }
}
