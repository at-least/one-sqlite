/// A heading of a README, by the names that a link leads to it by.
public struct ReadmeHeading {
  /// The one that GitHub makes of its text: in lower case, with a hyphen for each space, and without what is no letter, digit,
  /// hyphen or underscore.
  public let link: String
  /// Those of the lines right above it that are an `<a name="…"></a>` each.
  public let oldNames: [String]
  /// Whether a line that begins with "1. " is under it.
  public private(set) var hasSteps = false

  public static func all(in readme: String) -> [ReadmeHeading] {
    var isInCode = false
    var names: [String] = []
    var headings: [ReadmeHeading] = []
    for line in readme.split(separator: "\n") {
      if line.hasPrefix("```") { isInCode.toggle() }
      if isInCode { continue }
      if let anchor = line.wholeMatch(of: /<a name="([^"]+)"><\/a>/) {
        names.append(String(anchor.1))
        continue
      }
      if let text = line.wholeMatch(of: /#{1,6} +(.+)/)?.1 {
        let link = text.lowercased().replacing(" ", with: "-").filter {
          $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
        }
        headings.append(ReadmeHeading(link: link, oldNames: names))
      } else if line.hasPrefix("1. "), !headings.isEmpty {
        headings[headings.count - 1].hasSteps = true
      }
      names = []
    }
    return headings
  }
}
