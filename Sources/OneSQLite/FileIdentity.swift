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

  /// Of the file at the path, its bytes and the 0 that ends them; nil where the system finds none, and where a link stands
  /// there, whatever it leads to. A path given here is one that SQLite has resolved, or that with `-wal` or `-shm` after it, and
  /// SQLite has no link open there. One that came since leads each other program to a log and a `-shm` file beside the link's
  /// target, so the file at its end is lost here though it is the same one. A link to a folder on the way is followed: all three
  /// files are behind it. No file is opened: the close would drop SQLite's locks on it.
  init?(at path: [CChar]) {
    guard let file = Look(at: path).file else { return nil }
    self = file
  }

  /// What one question to the system found at a path. Whether a file is still there and how it is lost are both told by it: by a question for
  /// each, a file that is put back between the two would be told as replaced by itself.
  struct Look {
    /// As `FileIdentity.init(at:)` gives it.
    let file: FileIdentity?
    /// How a file that was at the path is lost there, where `file` is not that one: anything else that stands there replaced it, a link to
    /// nowhere too.
    let lossOfAnother: SQLiteLostFile.Loss

    init(at path: [CChar]) {
      var found = stat()
      let isSomethingThere = unsafe lstat(path, &found) == 0
      file =
        isSomethingThere && found.st_mode & S_IFMT != S_IFLNK ? FileIdentity(found) : nil
      lossOfAnother = isSomethingThere ? .replaced : .missing
    }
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
