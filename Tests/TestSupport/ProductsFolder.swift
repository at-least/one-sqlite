public import Foundation

/// The folder the build puts its products in: the first that holds OneSQLite.swiftmodule of the test runner's path, the test
/// bundle's path and the two folders above each. The bundle is a start too: on macOS the runner is the xctest host, in
/// the toolchain.
public func productsFolder() throws -> URL {
  let fileManager = FileManager.default
  let starts = [Bundle.main.executableURL, Bundle(for: Anchor.self).bundleURL].compactMap { $0 }
  for start in starts {
    var folder = start
    for _ in 0..<3 {
      if fileManager.fileExists(atPath: folder.appending(path: "OneSQLite.swiftmodule").path) {
        return folder
      }
      folder.deleteLastPathComponent()
    }
  }
  throw TestSupportFailure(
    "productsFolder() found no OneSQLite.swiftmodule at \(starts.map(\.path)) or in the two folders above each, wanted it beside the built tests: "
      + "run swift build --build-tests; where it is built, correct the folders productsFolder() in Tests/TestSupport/ProductsFolder.swift looks in"
  )
}

private final class Anchor {}
