#pragma once

#include "sqlite3.h"

// Gives SQLite the allocator of a program's own, before its first call into SQLite. Returns SQLite's code. Here because
// sqlite3_config is variadic, which Swift cannot call.
int csqlite_configure_memory(const sqlite3_mem_methods *methods);
