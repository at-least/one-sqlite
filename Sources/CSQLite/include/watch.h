#pragma once

#include "sqlite3.h"

// What the lock is for that a connection has just asked for.
typedef enum csqlite_lock_of_the_log {
  // SQLite's lock of a checkpoint, by which each copy of the log into the file begins, one that SQLite makes by itself too.
  csqlite_lock_to_copy,
  // The lock of every read out of the log, by which the log begins anew: a write then writes over its first frames, and a checkpoint
  // that is to cut the log cuts it.
  csqlite_lock_to_begin_anew,
  // Any other that no two connections have at once, as that of a write.
  csqlite_lock_other
} csqlite_lock_of_the_log;

// Who is told what a connection meets, and is asked before it copies its log. `told` and `asked` are called inside the calls of SQLite's, on
// the thread that makes them, and may ask SQLite of the open files alone.
typedef struct csqlite_watch {
  void *context;
  // Each code that SQLite finds, whether or not a call answers it: before the transaction in which it was found lets go of its locks. SQLite
  // says of no code which file it is of. So those of a malformed file and of one that is no database can be of a temporary file too, or of
  // the copy that VACUUM INTO writes, but for the one that `the_copy_is_no_database` tells. SQLITE_IOERR_SHORT_READ is told of the log alone.
  void (*told)(void *context, int extended_code);
  // Once SQLite has the lock, and each time it finds it taken. SQLITE_OK for going on. Any other code is what SQLite is answered in place of the
  // lock, which it then does not have.
  int (*asked)(void *context, csqlite_lock_of_the_log lock);
  // The reads of the database's file that it was too short for. SQLite takes such a page for one of zeros and says nothing. The thread that uses
  // the connection may set it back to 0 between two calls.
  int reads_past_the_end;
  // Set to 1 by the thread that uses the connection right before VACUUM INTO, and back to 0 after it. It is 0 from the moment at which the
  // connection has a lock on the log for a read of the database, without which it reads no page of it: a file that SQLite finds to be no
  // database before that is the copy, which it opens first.
  int reads_the_copy_alone;
  // 1 once SQLite has found so that the copy is no database, as something wrote into its file before SQLite did: `told` is not called with that
  // code. The thread sets it back to 0 before the next VACUUM INTO.
  int the_copy_is_no_database;
  sqlite3_file *file;
  const sqlite3_io_methods *methods_of_the_file;
  sqlite3_io_methods watched_file;
  sqlite3_file *log;
  const sqlite3_io_methods *methods_of_the_log;
  sqlite3_io_methods watched_log;
} csqlite_watch;

// For a connection that is in WAL and has its log open, from here until it is closed: `watch` has `context`, `told` and `asked`, and stays where it
// is for as long. Returns SQLite's code. Where it is not SQLITE_OK nothing is watched.
int csqlite_begin_watching(sqlite3 *db, csqlite_watch *watch);

// Names the connection that the calling thread uses from here on, by its watch, and returns the one that was named before. SQLite says what it
// finds without the connection. NULL for one that has no watch, as while it is opened: what SQLite says then is told to nobody.
csqlite_watch *csqlite_watch_on_this_thread(csqlite_watch *watch);
