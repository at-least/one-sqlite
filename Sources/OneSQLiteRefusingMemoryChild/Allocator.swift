import CSQLite
import Foundation
import Synchronization

/// The size of the one allocation of SQLite's that this process refuses, from the moment it is set; 0 at first refuses none.
/// SQLite calls the allocator below on whatever thread allocates, and waits for its answer, so the thread that sets this and
/// those share it by that lock alone.
let refusedSize = Mutex<Int32>(0)

/// The bytes before each block the allocator gives, where the block's size is kept for `xSize`: a multiple of the alignment of
/// malloc's own blocks, which the block keeps.
let sizeField = 16

func allocate(_ size: Int32) -> UnsafeMutableRawPointer? {
  guard let block = unsafe malloc(Int(size) + sizeField) else { return nil }
  unsafe block.storeBytes(of: size, as: Int32.self)
  return unsafe block + sizeField
}

func block(of allocation: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer {
  unsafe allocation - sizeField
}

func isRefused(_ size: Int32) -> Bool { refusedSize.withLock { $0 == size } }

/// From now on, the allocation of `size` bytes fails, as the system's own would have run out of memory.
func refuseAllocations(ofSize size: Int32) { refusedSize.withLock { $0 = size } }

/// The allocator of the system's, but for one size. SQLite copies the methods at the configuration, so the caller's value is
/// its own.
func memoryMethods() -> sqlite3_mem_methods {
  unsafe sqlite3_mem_methods(
    xMalloc: { size in isRefused(size) ? nil : unsafe allocate(size) },
    xFree: { allocation in
      if let allocation = unsafe allocation { unsafe free(block(of: allocation)) }
    },
    xRealloc: { allocation, size in
      if isRefused(size) { return nil }
      guard let allocation = unsafe allocation else { return unsafe allocate(size) }
      guard let grown = unsafe realloc(block(of: allocation), Int(size) + sizeField) else {
        return nil
      }
      unsafe grown.storeBytes(of: size, as: Int32.self)
      return unsafe grown + sizeField
    },
    xSize: { allocation in unsafe allocation.map { unsafe block(of: $0).load(as: Int32.self) } ?? 0
    },
    xRoundup: { size in (size + 7) & ~7 },
    xInit: { _ in SQLITE_OK },
    xShutdown: { _ in },
    pAppData: nil)
}
