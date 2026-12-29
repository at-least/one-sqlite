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
  /// files are behind it. No file is opened: the close would drop SQLite's locks on it. For an open, to which a path that the system
  /// does not answer about is one without the file: it is refused then, and nothing is noted as lost.
  init?(at path: [CChar]) {
    guard let file = (try? Look(at: path))?.file else { return nil }
    self = file
  }

  /// The reason for which the system, or SQLite that asked it, did not do what a look asked: an errno.
  struct Reason: Error { let number: Int32 }

  /// What the system answers to one question of a look for lost files. Each of them is asked by this: where a signal interrupted it (EINTR), as a
  /// file system in user space (FUSE) can answer, only the next call has the answer, and every other reason stands a moment later too.
  /// `question` gives nil where it was not answered, with the reason in errno.
  static func asked<Answer>(_ question: () -> Answer?) throws(Reason) -> Answer {
    while true {
      errno = 0
      if let answer = question() { return answer }
      let reason = errno
      if reason != EINTR { throw Reason(number: reason) }
    }
  }

  /// The system did not say what is at a path, or how long a file is: the file can be there as it was. No loss is told of that file, and a look
  /// notes of it that the system did not say.
  struct NotAnswered: Error {
    /// Which path it is and what the system said.
    let words: String

    init(words: String) { self.words = words }

    /// Nil for a reason that is an answer: nothing is at the path, or this process does not get there and so has no file there.
    init?(_ reason: Int32, at path: [CChar]) {
      switch reason {
      case ENOENT, ENOTDIR, EACCES, EPERM, ELOOP: return nil
      default: self.init(ofTheOpenFileAt: path, reason)
      }
    }

    /// Of a file that is open, for which each reason, an errno, is a failure.
    init(ofTheOpenFileAt path: [CChar], _ reason: Int32) {
      words =
        "the system did not say what is at `\(FileLayer.text(of: path))`: \(Self.text(of: reason))"
    }

    init(howLongTheFileIsAt path: [CChar], _ reason: Int32) {
      words =
        "the system did not say how long the file at `\(FileLayer.text(of: path))` is: \(Self.text(of: reason))"
    }

    private static func text(of reason: Int32) -> String {
      "\(unsafe String(cString: strerror(reason))) (errno \(reason))"
    }
  }

  /// What one question to the system found at a path. Whether a file is still there and how it is lost are both told by it: by a question for
  /// each, a file that is put back between the two would be told as replaced by itself. A reason that is no answer is thrown.
  struct Look {
    /// As `FileIdentity.init(at:)` gives it.
    let file: FileIdentity?
    /// How a file that was at the path is lost there, where `file` is not that one: anything else that stands there replaced it, a link to
    /// nowhere too.
    let lossOfAnother: SQLiteLostFile.Loss

    init(at path: [CChar]) throws(NotAnswered) {
      var found = stat()
      do throws(Reason) {
        try FileIdentity.asked { unsafe lstat(path, &found) == 0 ? () : nil }
      } catch {
        if let failure = NotAnswered(error.number, at: path) { throw failure }
        file = nil
        lossOfAnother = .missing
        return
      }
      file = found.st_mode & S_IFMT != S_IFLNK ? FileIdentity(found) : nil
      lossOfAnother = .replaced
    }
  }

  /// Whether the volume at `path` gives a file another number with its first byte than it had with none: a FAT or exFAT one on an
  /// Apple system, which counts by the place of the file's first block. Nil where nothing is at the path any more.
  static func changesWithTheFirstByte(at path: [CChar]) throws(NotAnswered) -> Bool? {
    #if canImport(Darwin)
      var volume = statfs()
      do throws(Reason) {
        try asked { unsafe statfs(path, &volume) == 0 ? () : nil }
      } catch {
        if let failure = NotAnswered(error.number, at: path) { throw failure }
        return nil
      }
      let kind = withUnsafeBytes(of: volume.f_fstypename) { name in
        unsafe String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
      }
      return kind == "msdos" || kind == "exfat"
    #else
      return false
    #endif
  }
}
