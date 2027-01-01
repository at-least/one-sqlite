import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// A task given it runs on the thread that gives the task its turn, at once and until its next wait. A lane's thread resumes a caller
/// by `continuation.resume`, which gives that turn: so a task on this runs on from its `await` on that very thread, before the thread goes
/// on with what it does after the resumption. For a test of that order.
private final class OnTheResumingThread: TaskExecutor {
  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    unsafe job.runSynchronously(on: asUnownedTaskExecutor())
  }
}

@Suite(.timeLimit(.minutes(testLimitInMinutes))) struct LaneTests {
  /// How a call ends on its connection. Each has its caller told by the lane's thread, once the connection is the lane's own again.
  enum WayACallEnds: CaseIterable, Sendable {
    /// By the body's end, as a `read` and a `write` end: the caller has the body's value.
    case body
    /// By the `begin` of the call's frame, which throws: the frame is undone and ended, and the caller has the error.
    case beginThatThrows
    /// By the work that `afterTheCalls` puts after the calls, as the look of a close is: the caller has what the work gives.
    case afterTheCalls
  }

  private struct RefusedAtTheBegin: Error {}

  private func connections(_ count: Int, in folder: URL) throws -> [Connection] {
    let path = folder.appending(path: "test.db").path
    return try (0..<count).map { _ in
      try Connection(writing: path, file: .madeIfMissing, busyTimeout: .seconds(1))
    }
  }

  /// SQLite's connection is used by one thread at a time, and the compiler does not see a lane give the same one to two.
  @Test func callsThatRunSideBySideEachHaveAConnectionOfTheirOwn() async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let lane = Lane(try connections(4, in: folder))
        try lane.start(named: "sqlite test")
        let latches = (0..<4).map { _ in holds.latch() }
        let calls = latches.map { latch in
          holds.task {
            try await lane.perform { connection in
              try latch.hold()
              return ObjectIdentifier(connection)
            }
          }
        }
        for latch in latches { try await latch.waitEntered() }
        for latch in latches { latch.release() }
        var had: Set<ObjectIdentifier> = []
        for call in calls { had.insert(try await call.value) }
        #expect(had.count == 4, "four calls side by side ran on \(had.count) connections, want 4")
        await lane.closeAndWait()
      }
    }
  }

  /// A lane whose open goes no further: its threads look for a connection as they are woken, and find none.
  @Test func theConnectionsTakenBackAreAllThereAndNoThreadHasOne() async throws {
    try await withScratch { folder in
      let lane = Lane(try connections(4, in: folder))
      try lane.start(named: "sqlite test")
      let back = lane.takeBack()
      #expect(Set(back.map(ObjectIdentifier.init)).count == 4)
      for connection in back {
        #expect(try connection.pragma("PRAGMA schema_version", during: .open) == "0")
        connection.close()
      }
      #expect(try openPaths().filter { $0.contains(folder.lastPathComponent) } == [])
    }
  }

  /// A caller that has its answer finds its call off the lane's count, whichever way the call ended. `Closing` reads `hasNoCall` as a
  /// `close(waitingAtMost:)` is made, and a program makes one with `.zero` right after the `await` of its last call, of which the
  /// documentation says that it closes then. The caller's task here runs on the lane's thread from its resumption, and looks at the lane
  /// before that thread goes on: so the order is made on purpose in which a close was told `.stillOpenAsCallsRun` for a call that had
  /// ended, as `CloseWithABoundTests.aBoundOfZeroClosesADatabaseWithNoCallUnderWay` met it in 2 of 6 runs.
  @Test(arguments: WayACallEnds.allCases)
  func aCallerThatHasItsAnswerFindsItsCallOffTheCountOfTheLane(_ way: WayACallEnds) async throws {
    try await withScratch { folder in
      try await withHolds { holds in
        let lane = Lane(try connections(1, in: folder))
        try lane.start(named: "sqlite test")
        let looked = try await holds.task(executorPreference: OnTheResumingThread()) {
          var thrown: (any Error)?
          do {
            switch way {
            case .body:
              try await lane.perform { _ in }
            case .beginThatThrows:
              try await lane.perform(
                in: Lane.Frame(
                  begin: { _ in throw RefusedAtTheBegin() }, commit: { _ in }, undo: { _ in },
                  end: { _ in })
              ) { _ in }
            case .afterTheCalls:
              _ = await lane.afterTheCalls { _ in }
            }
          } catch {
            // no await from here to the look: this runs in the resumption of this task on the lane's thread, which goes on once it returns
            thrown = error
          }
          return (hasNoCall: lane.hasNoCall, thrown: thrown)
        }.value
        let why =
          "the lane still counted the call as under way (callsUnderWay) once its caller had its answer, so a "
          + "close(waitingAtMost: .zero) made right after that call is told .stillOpenAsCallsRun though nothing runs; wanted the call "
          + "off the count before the caller is told, which Lane.serve does with what Job.run and afterTheCalls give it: look there, "
          + "where the thread is to take the call off callsUnderWay first and tell the caller then"
        #expect(looked.hasNoCall, "\(way): \(why)")
        switch way {
        case .beginThatThrows:
          #expect(looked.thrown is RefusedAtTheBegin, "\(looked.thrown as Any)")
        case .body, .afterTheCalls:
          #expect(looked.thrown == nil, "\(looked.thrown as Any)")
        }
        await lane.closeAndWait()
      }
    }
  }
}
