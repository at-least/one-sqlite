import Foundation

/// Which file the system had at a path at one moment: another file put there has another number, while one that was cut,
/// written to or renamed keeps its own.
struct FileIdentity: Hashable, Sendable {
  private let volume: UInt64
  private let number: UInt64

  init(_ found: stat) {
    volume = UInt64(truncatingIfNeeded: found.st_dev)
    number = UInt64(truncatingIfNeeded: found.st_ino)
  }

  /// Of the file that the path leads to, its bytes and the 0 that ends them; nil where the system finds none. No file is
  /// opened: the close would drop SQLite's locks on it.
  init?(at path: [CChar]) {
    var found = stat()
    guard unsafe stat(path, &found) == 0 else { return nil }
    self.init(found)
  }

  /// Whether the volume at `path` gives a file another number with its first byte than it had with none: a FAT or exFAT one on an
  /// Apple system, which counts by the place of the file's first block.
  static func changesWithTheFirstByte(at path: [CChar]) -> Bool {
    #if canImport(Darwin)
      var volume = statfs()
      guard unsafe statfs(path, &volume) == 0 else { return false }
      let kind = withUnsafeBytes(of: volume.f_fstypename) { name in
        unsafe String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
      }
      return kind == "msdos" || kind == "exfat"
    #else
      return false
    #endif
  }
}
