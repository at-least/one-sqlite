import Foundation
import TestSupport
import Testing

@testable import OneSQLite

/// The words of an installed program's errors link to the README of today, as they name no version: so its steps can be mended
/// after a release, and so a heading that a release links to stays for good.
@Suite struct ReadmeHeadingsTests {
  /// The links in the words of the errors, each with the first version that has it. One is added, and none is ever taken away.
  private static let linkedByReleases = [
    ("a-log-without-its-database", "0.19.1"),
    ("an-empty-file-without-a-log", "0.20.0"),
    ("a-file-that-was-replaced-during-the-open", "0.20.0"),
    ("watch-the-files-of-an-open-database", "0.21.0"),
    ("a-file-that-is-no-database", "0.21.1"),
    ("read-the-rows-out-of-a-damaged-file", "0.21.1"),
    ("before-you-open-a-database-that-was-moved", "0.22.0"),
  ]

  private func faults(ofTheHeadingsIn readme: String) -> [String] {
    let headings = ReadmeHeading.all(in: readme)
    return Self.linkedByReleases.compactMap { link, version in
      if headings.contains(where: { $0.link == link || $0.oldNames.contains(link) }) { return nil }
      return
        "README has no heading #\(link), to which the errors of OneSQLite \(version) and later link: a program built with one is installed, and who reads its words would look for the steps by which no row is lost, and find none. The heading may not go. Where it was renamed, write its old name in a line of its own right above the new heading: <a name=\"\(link)\"></a>. Where its steps moved, write that line above the heading that has them now. README's headings are \(headings.map(\.link))"
    }
  }

  private func readme() throws -> String {
    try String(contentsOf: packageRoot.appending(path: "README.md"), encoding: .utf8)
  }

  @Test func eachHeadingThatAReleasedVersionsErrorsLinkToIsThere() throws {
    #expect(faults(ofTheHeadingsIn: try readme()) == [])
  }

  @Test func aHeadingThatIsRenamedKeepsItsOldNameAsAnAnchor() throws {
    let heading = "\n## A file that is no database\n"
    let readme = try readme()
    try #require(readme.contains(heading))
    let renamed = readme.replacing(heading, with: "\n## A file of another kind\n")
    let refused = try #require(faults(ofTheHeadingsIn: renamed).first)
    let anchor = "<a name=\"a-file-that-is-no-database\"></a>"
    #expect(refused.contains(anchor), "\(refused)")
    #expect(
      faults(
        ofTheHeadingsIn: readme.replacing(
          heading, with: "\n\(anchor)\n## A file of another kind\n")) == [])
    #expect(
      faults(ofTheHeadingsIn: renamed + "\n\(anchor)\n\nNo heading.\n").count == 1,
      "an anchor above no heading leads to no steps")
  }

  /// Else a heading that the next version links to could go after it. A link that is written out, not by `ReadmeSteps`, is
  /// refused by the check `links` of one-gate.json.
  @Test func eachLinkInTheWordsOfTheErrorsIsAmongThoseThatStay() {
    let kept = Self.linkedByReleases.map(\.0)
    for link in ReadmeSteps.allCases.map(\.rawValue) {
      #expect(
        kept.contains(link),
        "ReadmeSteps in Sources/OneSQLite/Words.swift links to README's #\(link), which is not in ReadmeHeadingsTests.linkedByReleases: add (\"\(link)\", \"<the next version>\") there, as a program built with that version leads its reader to this heading for good"
      )
    }
  }
}
