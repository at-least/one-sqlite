import Foundation
import TestSupport
import Testing

/// What TestSupport's `standardError(_:endedBy:)` says of an exit test whose program's standard error did not come: of each system, on each.
@Suite struct NoStandardErrorTests {
  private static let fixOfTheBound =
    "Run the tests by one-gate test, which bounds how many run at once"
  private static let fixUnknown =
    "The fix cannot be known from here: look at what the body of the exit test has the program write before it ends by exit code 3, and whether its standard error went elsewhere"

  private static func words(onMacOS: Bool, _ lowestFree: LowestFreeDescriptor) -> String {
    whyNoStandardErrorCame(onMacOS: onMacOS, lowestFree: lowestFree, status: "exit code 3")
  }

  @Test(arguments: [Int32(10_240), 10_241, 200_000])
  func onMacOSANumberFrom10240OnIsTheCauseAndHasItsFix(_ number: Int32) {
    let words = Self.words(onMacOS: true, .number(number))
    #expect(
      words.contains("the lowest free descriptor of this process is now \(number). "), "\(words)")
    #expect(words.hasSuffix(Self.fixOfTheBound), "\(words)")
    #expect(!words.contains("cannot be known"), "\(words)")
  }

  @Test(arguments: [Int32(3), 10_239])
  func onMacOSALowerNumberIsToldAndTheFixIsNotKnown(_ number: Int32) {
    let words = Self.words(onMacOS: true, .number(number))
    #expect(words.hasPrefix(Self.fixUnknown), "\(words)")
    #expect(words.contains("is now \(number), so that is not seen to be the cause"), "\(words)")
    #expect(!words.contains("one-gate"), "\(words)")
  }

  @Test func onMacOSANumberThatTheSystemDidNotGiveIsToldByItsReason() {
    let words = Self.words(onMacOS: true, .unknown(errno: EMFILE))
    #expect(words.hasPrefix(Self.fixUnknown), "\(words)")
    #expect(words.contains("failed with errno \(EMFILE), "), "\(words)")
    #expect(!words.contains("one-gate"), "\(words)")
  }

  /// No other system has the bound, whatever the number.
  @Test(arguments: [LowestFreeDescriptor.number(3), .number(200_000), .unknown(errno: EMFILE)])
  func onAnotherSystemNothingIsSaidOfTheBound(_ lowestFree: LowestFreeDescriptor) {
    let words = Self.words(onMacOS: false, lowestFree)
    #expect(words.hasPrefix(Self.fixUnknown), "\(words)")
    #expect(!words.contains("macOS"), "\(words)")
    #expect(!words.contains("descriptor"), "\(words)")
  }
}
