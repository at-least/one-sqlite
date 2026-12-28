#include "watch.h"

#include <stddef.h>
#include <string.h>

static _Thread_local csqlite_watch *watch_of_this_thread;

// SQLite's error log, one for the process. A damaged page is said here as it is found, and an error of a statement before the statement ends.
static void log_of_errors(void *unused, int code, const char *words) {
  (void)unused;
  (void)words;
  csqlite_watch *watch = watch_of_this_thread;
  if (watch == 0) return;
  // of the log read_of_the_log tells it, and SQLite makes no error of it for the database's file. Here it is of a temporary file
  if (code == SQLITE_IOERR_SHORT_READ) return;
  if (code == SQLITE_NOTADB && watch->reads_the_copy_alone) {
    // twice for one VACUUM INTO: for the ATTACH inside it, and for itself
    watch->the_copy_is_no_database = 1;
    return;
  }
  watch->told(watch->context, code);
}

// A page that is gone from the log is an error of the read alone, by which SQLite can end the transaction before anything is logged.
static int read_of_the_log(sqlite3_file *file, void *bytes, int count, sqlite3_int64 offset) {
  // SQLite gives the file alone, and its methods stand in the watch
  csqlite_watch *watch =
      (csqlite_watch *)((char *)file->pMethods - offsetof(csqlite_watch, watched_log));
  int code = watch->methods_of_the_log->xRead(file, bytes, count, offset);
  if (code == SQLITE_IOERR_SHORT_READ) watch->told(watch->context, code);
  return code;
}

// A first page that is no database's: SQLite lets go of the log before it says so. Of the bytes that it looks at these are the same in every
// database (https://sqlite.org/fileformat.html, 1.3); for a wrong page size among the others the error log is told, a moment later. The first
// page of a database that is open is read from its file only where the log has none, and there it is whole.
static int read_of_the_file(sqlite3_file *file, void *bytes, int count, sqlite3_int64 offset) {
  csqlite_watch *watch =
      (csqlite_watch *)((char *)file->pMethods - offsetof(csqlite_watch, watched_file));
  int code = watch->methods_of_the_file->xRead(file, bytes, count, offset);
  if (code == SQLITE_IOERR_SHORT_READ) watch->reads_past_the_end += 1;
  if ((code == SQLITE_OK || code == SQLITE_IOERR_SHORT_READ) && offset == 0 && count >= 100 &&
      (memcmp(bytes, "SQLite format 3", 16) != 0 || memcmp((char *)bytes + 21, "\100\040\040", 3) != 0)) {
    watch->told(watch->context, SQLITE_NOTADB);
  }
  return code;
}

// The locks of the `-shm` file (https://sqlite.org/walformat.html, 2.3): 0 of a write, 1 of a checkpoint, 2 of a recovery, and 3 to 7 of the
// reads, of which 3 is that of the reads that read the file alone.
static csqlite_lock_of_the_log lock_of(int first, int count) {
  if (first == 1 && count == 1) return csqlite_lock_to_copy;
  if (first == 4 && count == SQLITE_SHM_NLOCK - 4) return csqlite_lock_to_begin_anew;
  return csqlite_lock_other;
}

static int lock_of_the_file(sqlite3_file *file, int first, int count, int flags) {
  csqlite_watch *watch =
      (csqlite_watch *)((char *)file->pMethods - offsetof(csqlite_watch, watched_file));
  int code = watch->methods_of_the_file->xShmLock(file, first, count, flags);
  if (code == SQLITE_OK && flags == (SQLITE_SHM_LOCK | SQLITE_SHM_SHARED)) {
    watch->reads_the_copy_alone = 0;
  }
  if (flags != (SQLITE_SHM_LOCK | SQLITE_SHM_EXCLUSIVE)) return code;
  if (code != SQLITE_OK && code != SQLITE_BUSY) return code;
  int answer = watch->asked(watch->context, lock_of(first, count));
  if (answer == SQLITE_OK) return code;
  if (code == SQLITE_OK) {
    watch->methods_of_the_file->xShmLock(
        file, first, count, SQLITE_SHM_UNLOCK | SQLITE_SHM_EXCLUSIVE);
  }
  return answer;
}

// Who gave the file its methods can have more to do as it is closed, and finds its own again.
static int close_of_the_file(sqlite3_file *file) {
  csqlite_watch *watch =
      (csqlite_watch *)((char *)file->pMethods - offsetof(csqlite_watch, watched_file));
  file->pMethods = watch->methods_of_the_file;
  return file->pMethods->xClose(file);
}

static int close_of_the_log(sqlite3_file *file) {
  csqlite_watch *watch =
      (csqlite_watch *)((char *)file->pMethods - offsetof(csqlite_watch, watched_log));
  file->pMethods = watch->methods_of_the_log;
  return file->pMethods->xClose(file);
}

int csqlite_begin_watching(sqlite3 *db, csqlite_watch *watch) {
  // the same for each call, and SQLite takes it at any time
  int code = sqlite3_config(SQLITE_CONFIG_LOG, log_of_errors, (void *)0);
  if (code != SQLITE_OK) return code;
  code = sqlite3_file_control(db, "main", SQLITE_FCNTL_FILE_POINTER, &watch->file);
  if (code != SQLITE_OK) return code;
  code = sqlite3_file_control(db, "main", SQLITE_FCNTL_JOURNAL_POINTER, &watch->log);
  if (code != SQLITE_OK) return code;
  if (watch->file == 0 || watch->file->pMethods == 0 || watch->log == 0 ||
      watch->log->pMethods == 0) {
    return SQLITE_NOTFOUND;
  }
  watch->methods_of_the_file = watch->file->pMethods;
  watch->watched_file = *watch->file->pMethods;
  watch->watched_file.xClose = close_of_the_file;
  watch->watched_file.xRead = read_of_the_file;
  watch->watched_file.xShmLock = lock_of_the_file;
  watch->file->pMethods = &watch->watched_file;
  watch->methods_of_the_log = watch->log->pMethods;
  watch->watched_log = *watch->log->pMethods;
  watch->watched_log.xClose = close_of_the_log;
  watch->watched_log.xRead = read_of_the_log;
  watch->log->pMethods = &watch->watched_log;
  return SQLITE_OK;
}

csqlite_watch *csqlite_watch_on_this_thread(csqlite_watch *watch) {
  csqlite_watch *before = watch_of_this_thread;
  watch_of_this_thread = watch;
  return before;
}
