public import OneSQLite

/// For a test: why each database of this process at `path` stays open that nothing can call any more. None where each was closed.
///
///     #expect(await whyDatabasesStayOpen(at: path) == [])
///
/// A `SQLiteDatabase` that is let go without a close, after a file of it was lost or found damaged, or while the system does not say whether one is
/// lost, keeps the connection that writes open until the process ends, with its files. So does one whose close returned
/// `SQLiteClose.takesNoCallsAndKeepsItsFilesOpen`. A program can have its rows saved by that. In a test it is a forgotten
/// `db.closeGivingUpLostFiles()`, which costs each test that comes later its open files, and of which only a line on the standard error tells. Ask at the end of a test that takes a file
/// away or has SQLite find damage, once it holds the database no more: the answer has a reason for each that stays open, in the order in which
/// they ended.
///
/// A database closes itself on a thread of its own, some time after it is let go. This waits for the end of each at `path` that was let go before the
/// call, so it never says that none stays open while one has not decided yet. A caller that is cancelled waits too.
///
/// **It does not see a database that something still holds**: a variable of the test, a task that has not ended, an object of the program under
/// test. That one is open, and may be closed or let go later. So the test ends first whatever holds it, and makes the database in a function or a `do`
/// of its own: Swift may let go of a variable at any time after its last use, or at the end of its scope.
///
/// Tests that run side by side share the process, so only the databases at `path` are told of: give each test a path of its own. `path` is the one
/// that the open was given, or another by which SQLite finds the same file, as one through a link. A path at which no database was ever
/// opened has none that stays open, so a wrong one is not found out here.
public func whyDatabasesStayOpen(at path: String) async -> [SQLiteReasonToKeepTheLog] {
  await EndsOfDatabases.ofThisProcess.whyTheyStayOpen(at: path)
}
