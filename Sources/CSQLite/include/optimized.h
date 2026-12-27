#pragma once

#include <stdbool.h>

// Whether this target's C was compiled with optimization, sqlite3.c with it: the same flags compile both.
bool csqlite_compiled_optimized(void);
