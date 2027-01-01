public import Foundation
import Testing

/// The command, where README gives it.
public func commandOfREADME(_ command: String) throws -> String {
  let readme = try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
  return try #require(
    readme.contains(command) ? command : nil,
    "README does not give the command `\(command)`: correct it, or what this test runs")
}

/// The commands of README that make a file of a log, `kept/app.db-wal`, whose database is gone: `copy/app.db`.
public let commandsThatMakeAFileOfTheLog = [
  "sqlite3 copy/app.db \"PRAGMA page_size = 4096; PRAGMA user_version = 0\"",
  "dd if=/dev/zero of=copy/app.db bs=1 count=1 seek=1073741823 conv=notrunc",
  "dd if=/dev/zero of=copy/app.db bs=1 count=4 seek=92 conv=notrunc",
  "cp kept/app.db-wal copy/app.db-wal",
  "sqlite3 copy/app.db \"PRAGMA wal_checkpoint\"",
]

/// What a line of README's commands prints, given in the folder, with this package's own `sqlite3`. Throws where it ends with
/// another status than 0, or where a command of a pipe of it does.
public func shell(_ command: String, in folder: URL) async throws -> String {
  let ended = try await shellToItsEnd(command, in: folder)
  guard ended.status == 0 else {
    throw TestSupportFailure(
      "shell(_:in:) ran `\(command)` in \(folder.path), which ended with \(ended.status) and printed \(ended.printed.debugDescription), wanted 0: "
        + "mend the command, or take shellToItsEnd(_:in:) where another status is what it is to end with"
    )
  }
  return ended.printed
}

/// As `shell(_:in:)`, for a command that is to end with another status than 0.
public func shellToItsEnd(_ command: String, in folder: URL) async throws -> Child.Ended {
  // the paths as arguments, so that none is read as a part of the line; the command in braces, so that all of it is behind the cd
  let child = try Child(
    "/bin/sh",
    arguments: [
      "-c", "set -o pipefail; cd \"$1\" && PATH=\"$2:$PATH\" && {\n\(command)\n}", "sh",
      folder.path,
      try productsFolder().path,
    ], joiningErrors: true)
  return try await onAThreadOfItsOwn {
    try child.toItsEnd(within: patience, awaiting: "the end of \(command)")
  }
}

/// The lines of a function of Swift in README or in a test's own file, from its first line of documentation to its end, without
/// the margin that it has there: so a test holds that README has the very function that it runs.
public func function(in text: String, beginningWith firstWords: String) throws -> [String] {
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
  let start = try #require(
    lines.firstIndex { $0.drop { $0 == " " }.hasPrefix(firstWords) },
    "no line begins with \"\(firstWords)\"")
  let margin = lines[start].prefix { $0 == " " }
  let end = try #require(
    lines[start...].firstIndex { $0 == margin + "}" },
    "no line ends the function whose documentation begins with \"\(firstWords)\"")
  return lines[start...end].map { String($0.dropFirst(margin.count)) }
}
