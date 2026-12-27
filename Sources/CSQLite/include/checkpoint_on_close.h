#pragma once

#include <stdbool.h>

#include "sqlite3.h"

// Whether the last connection to close copies the log into the file and deletes it, which SQLite does unless told.
// Returns SQLite's code. Here because sqlite3_db_config is variadic, which Swift cannot call.
int csqlite_set_checkpoint_on_close(sqlite3 *db, bool on);
