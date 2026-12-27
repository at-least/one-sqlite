#include "optimized.h"

bool csqlite_compiled_optimized(void) {
#ifdef __OPTIMIZE__
  return true;
#else
  return false;
#endif
}
