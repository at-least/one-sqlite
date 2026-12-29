import CSQLite

/// What `beginMeetingDamage(extendedCode:)` made of a database.
package enum MeetingDamage: Sendable {
  case begun
  /// Another call of it was made for this database, and stays for good.
  case hadBegun
  /// A call on this database met damage before, by this code, which `damageMet` keeps.
  case hadMet(Int32)
  /// The database has `auto_vacuum`, and so pages that say where the others belong. SQLite reads these without a look at what they are, and
  /// writes them back: what is falsified below would come into the file.
  case hasPagesOfPlaces
}

// OneSQLiteTesting's `letSQLiteFindDamage(extendedCode:in:)`, and nothing else, calls what is here. It takes the place of the methods by which
// SQLite reads the two open files of each connection, below the `csqlite_watch` that has done so before: the watch then sees what these give as
// it sees what the system gives. They falsify what is read, and never what is written: the files stay whole.
//
// A page is falsified where SQLite looks at it before it uses it, so that none comes back into a file:
// - for the code 11, one of a tree, whose first byte says of which kind it is (https://sqlite.org/fileformat.html, 1.6). With 0 there SQLite says
//   that the page is malformed, before it reads anything else of it. The first page of all begins with other bytes and is given as it is, as each
//   call reads it before its body runs; a free page and one of a long value begin with the number of another page, and so with 0 for the first
//   16 million pages: they are the ones that SQLite writes to without a look.
// - for the code 522, one of the log, which ends before the page as it does where it was cut. SQLite makes no error of it for the database's
//   file, whose missing pages it takes for zeros. So the pages are all brought into the log first.
extension SQLiteDatabase {
  /// Once it gave `.begun`, each connection reads every page anew, and so falsified, until it is closed. There is no end of it before, as a
  /// database that has met damage is never sound again.
  ///
  /// In a task of its own: a cancelled one would leave some connections without it. It begins on the writer as a call does, which a close under
  /// way refuses.
  package func beginMeetingDamage(extendedCode: Int32) async throws -> MeetingDamage {
    try await Task {
      let begun = try await writer.perform { connection in
        guard !Self.meetsDamage(connection) else { return MeetingDamage.hadBegun }
        if let code = connection.damage?.extendedCode { return .hadMet(code) }
        if extendedCode == SQLITE_CORRUPT {
          guard try connection.pragma("PRAGMA auto_vacuum", during: .statement) == "0" else {
            return .hasPagesOfPlaces
          }
        } else {
          try Self.bringEveryPageIntoTheLog(by: connection)
        }
        try Self.beginMeetingDamage(extendedCode, on: connection)
        return .begun
      }
      guard case .begun = begun else { return begun }
      try await onEachReader { connection in
        guard !Self.meetsDamage(connection) else { return false }
        try Self.beginMeetingDamage(extendedCode, on: connection)
        return true
      }
      return begun
    }.value
  }

  /// `work` on each reader, which gives false on one where it was done before. A close that has ended meanwhile ends this too.
  private func onEachReader(_ work: @escaping @Sendable (Connection) throws -> Bool) async throws {
    let (readers, threadCount) = (readers, readers.threadCount)
    var count = 0
    while count < threadCount {
      let turn = await withTaskGroup(of: Result<Bool, any Error>?.self) { group in
        for _ in 0..<threadCount {
          group.addTask {
            await readers.afterTheCalls { connection in
              let isDone = Result { try work(connection) }
              // holds the thread, so that one that has another connection takes the next call
              if case .success(false) = isDone { pause(.milliseconds(1)) }
              return isDone
            }
          }
        }
        return await group.reduce(into: []) { $0.append($1) }
      }
      for one in turn {
        guard let one else { return }
        if try one.get() { count += 1 }
      }
    }
  }

  /// VACUUM writes each page of the database anew, and so into the log. SQLite copies none of them into the file meanwhile: a page that was
  /// copied is read from the file.
  private static func bringEveryPageIntoTheLog(by connection: Connection) throws(SQLiteError) {
    let pages = try connection.pragma("PRAGMA wal_autocheckpoint", during: .vacuum)
    try connection.control("PRAGMA wal_autocheckpoint = 0", during: .vacuum)
    let vacuumed = Result { () throws(SQLiteError) in
      try connection.control("VACUUM", during: .vacuum)
    }
    try connection.control("PRAGMA wal_autocheckpoint = \(pages)", during: .vacuum)
    try vacuumed.get()
  }

  private static func meetsDamage(_ connection: Connection) -> Bool {
    let given = unsafe watchOfThisThread().pointee.methods_of_the_file.pointee.xRead
    return unsafe unsafeBitCast(given, to: UInt.self)
      == unsafeBitCast(readOfTheFile as MethodThatReads, to: UInt.self)
  }

  /// On the thread of `connection`, between two calls: no page is in use, so SQLite lets go of all that it has in memory.
  private static func beginMeetingDamage(_ extendedCode: Int32, on connection: Connection)
    throws(SQLiteError)
  {
    try connection.control("PRAGMA shrink_memory", during: .statement)
    let watch = unsafe watchOfThisThread()
    let file = unsafe FalseReads.over(watch.pointee.methods_of_the_file, extendedCode)
    unsafe file.pointee.methods.xRead = unsafe readOfTheFile
    unsafe file.pointee.methods.xShmLock = unsafe lockOfTheLog
    unsafe watch.pointee.methods_of_the_file = unsafe FalseReads.asMethods(file)
    // the one that the watch leaves to the file
    unsafe watch.pointee.watched_file.xLock = unsafe lockOfTheFile
    let log = unsafe FalseReads.over(watch.pointee.methods_of_the_log, extendedCode)
    unsafe log.pointee.methods.xRead = unsafe readOfTheLog
    unsafe watch.pointee.methods_of_the_log = unsafe FalseReads.asMethods(log)
  }
}

private typealias MethodThatReads =
  @convention(c) (
    UnsafeMutablePointer<sqlite3_file>?, UnsafeMutableRawPointer?, Int32, sqlite3_int64
  ) -> Int32

/// The methods of one open file, which SQLite and the watch know by the address of `methods`, the first of these, and what they need besides.
/// Only the thread of its connection comes to it.
@unsafe private struct FalseReads {
  var methods: sqlite3_io_methods
  /// What the watch had before, and the file gets back as it is closed.
  let before: UnsafePointer<sqlite3_io_methods>
  let extendedCode: Int32
  /// Of the database's file: true while SQLite copies the log into it, for which it reads each page as it is to write it.
  var isCopyingTheLog = false

  static func over(_ before: UnsafePointer<sqlite3_io_methods>, _ extendedCode: Int32)
    -> UnsafeMutablePointer<FalseReads>
  {
    let made = UnsafeMutablePointer<FalseReads>.allocate(capacity: 1)
    unsafe made.initialize(
      to: FalseReads(methods: before.pointee, before: before, extendedCode: extendedCode))
    unsafe made.pointee.methods.xClose = unsafe closeOfAFile
    return unsafe made
  }

  /// `methods` is an address that `over(_:_:)` gave.
  static func behind(_ methods: UnsafePointer<sqlite3_io_methods>)
    -> UnsafeMutablePointer<FalseReads>
  {
    unsafe UnsafeMutableRawPointer(mutating: methods).assumingMemoryBound(to: FalseReads.self)
  }

  static func asMethods(_ made: UnsafeMutablePointer<FalseReads>)
    -> UnsafePointer<sqlite3_io_methods>
  {
    unsafe UnsafeRawPointer(made).assumingMemoryBound(to: sqlite3_io_methods.self)
  }
}

/// That of the connection which this thread has: SQLite calls the methods of its files on no other.
private func watchOfThisThread() -> UnsafeMutablePointer<csqlite_watch> {
  let watch = unsafe csqlite_watch_on_this_thread(nil)
  _ = unsafe csqlite_watch_on_this_thread(watch)
  guard let watch = unsafe watch else {
    fatalError(
      "a fault of OneSQLite: a thread that uses a connection had no csqlite_watch on it, wanted that of the connection; look at Lane.serve, which has each connection put its own there, and at WatchOfThisThread, which takes it off for a while"
    )
  }
  return unsafe watch
}

/// SQLite reads a page whole, by itself, at its place. Whatever else it reads of the two files (the header of the log, or a page together with the
/// header of its frame, as it does to rebuild the `-shm` file and to sum the frames anew) has another length or place, and is given as it is.
private func isAPage(_ count: Int32, at offset: sqlite3_int64, ofTheLog: Bool) -> Bool {
  guard count >= 512, count.nonzeroBitCount == 1 else { return false }
  // https://sqlite.org/fileformat.html, 4.1 and 4.2: 32 bytes of the log's header, and 24 of a frame's before its page
  return ofTheLog
    ? offset >= 56 && (offset - 56) % (sqlite3_int64(count) + 24) == 0
    : offset % sqlite3_int64(count) == 0
}

/// For the code 11. The first page of all begins with an S, and is none of these.
private func falsify(_ bytes: UnsafeMutableRawPointer) {
  let kinds: [UInt8] = [2, 5, 10, 13]
  let kind = unsafe bytes.load(as: UInt8.self)
  if kinds.contains(kind) { unsafe bytes.storeBytes(of: 0, as: UInt8.self) }
}

private let readOfTheFile: MethodThatReads = { file, bytes, count, offset in
  let reads = unsafe FalseReads.behind(watchOfThisThread().pointee.methods_of_the_file)
  let code = unsafe reads.pointee.before.pointee.xRead(file, bytes, count, offset)
  if code == SQLITE_OK, unsafe reads.pointee.extendedCode == SQLITE_CORRUPT,
    let bytes = unsafe bytes,
    isAPage(count, at: offset, ofTheLog: false)
  {
    unsafe falsify(bytes)
  }
  return code
}

private let readOfTheLog: MethodThatReads = { log, bytes, count, offset in
  let watch = unsafe watchOfThisThread()
  let reads = unsafe FalseReads.behind(watch.pointee.methods_of_the_log)
  let before = unsafe reads.pointee.before
  let code = unsafe before.pointee.xRead(log, bytes, count, offset)
  guard code == SQLITE_OK, let bytes = unsafe bytes, isAPage(count, at: offset, ofTheLog: true)
  else { return code }
  if unsafe reads.pointee.extendedCode == SQLITE_CORRUPT {
    let isCopied = unsafe FalseReads.behind(watch.pointee.methods_of_the_file).pointee
      .isCopyingTheLog
    if !isCopied { unsafe falsify(bytes) }
    return code
  }
  // the number of the page, at the head of its frame
  var number: UInt32 = 0
  let codeOfTheHead = unsafe before.pointee.xRead(log, &number, 4, offset - 24)
  guard codeOfTheHead == SQLITE_OK else { return codeOfTheHead }
  // each call reads the first before its body
  if UInt32(bigEndian: number) == 1 { return code }
  unsafe bytes.initializeMemory(as: UInt8.self, repeating: 0, count: Int(count))
  return SQLITE_IOERR | 2 << 8
}

/// The lock of a checkpoint, 1 of those of the `-shm` file (https://sqlite.org/walformat.html, 2.3).
private let lockOfTheLog:
  @convention(c) (UnsafeMutablePointer<sqlite3_file>?, Int32, Int32, Int32) -> Int32 = {
    file, first, count, flags in
    let reads = unsafe FalseReads.behind(watchOfThisThread().pointee.methods_of_the_file)
    let code = unsafe reads.pointee.before.pointee.xShmLock(file, first, count, flags)
    if first == 1, count == 1, code == SQLITE_OK {
      unsafe reads.pointee.isCopyingTheLog = flags & SQLITE_SHM_LOCK != 0
    }
    return code
  }

/// SQLite has the whole file for itself only as the last connection closes, and then copies the log without a lock of the `-shm` file.
private let lockOfTheFile: @convention(c) (UnsafeMutablePointer<sqlite3_file>?, Int32) -> Int32 = {
  file, lock in
  let reads = unsafe FalseReads.behind(watchOfThisThread().pointee.methods_of_the_file)
  let code = unsafe reads.pointee.before.pointee.xLock(file, lock)
  if lock == SQLITE_LOCK_EXCLUSIVE, code == SQLITE_OK {
    unsafe reads.pointee.isCopyingTheLog = true
  }
  return code
}

/// The watch has given the file these methods back by then.
private let closeOfAFile: @convention(c) (UnsafeMutablePointer<sqlite3_file>?) -> Int32 = { file in
  guard let file = unsafe file, let methods = unsafe file.pointee.pMethods else {
    fatalError(
      "a fault of OneSQLite: SQLite closed a file without giving it, or one without methods, by those of beginMeetingDamage(extendedCode:); look at close_of_the_file and close_of_the_log in Sources/CSQLite/watch.c, which give a file these methods back before they close it"
    )
  }
  let reads = unsafe FalseReads.behind(methods)
  let before = unsafe reads.pointee.before
  unsafe file.pointee.pMethods = unsafe before
  unsafe reads.deallocate()
  return unsafe before.pointee.xClose(file)
}
