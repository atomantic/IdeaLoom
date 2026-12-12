import XCTest

final class PrivacyManifestTests: XCTestCase {
    private struct Manifest: Decodable {
        struct Entry: Decodable {
            let NSPrivacyAccessedAPIType: String
            let NSPrivacyAccessedAPITypeReasons: Set<String>
        }
        let NSPrivacyAccessedAPITypes: [Entry]
    }

    func testAppAndEmbeddedWidgetDeclareTheirOwnAPIReasons() throws {
        let app = Bundle.main.bundleURL
        let widget = app.appendingPathComponent("PlugIns/IdeaLoomWidgetExtension.appex")

        func reasons(in bundle: URL) throws -> [String: Set<String>] {
            let data = try Data(contentsOf: bundle.appendingPathComponent("PrivacyInfo.xcprivacy"))
            let manifest = try PropertyListDecoder().decode(Manifest.self, from: data)
            var result = [String: Set<String>]()
            for entry in manifest.NSPrivacyAccessedAPITypes {
                XCTAssertNil(result.updateValue(entry.NSPrivacyAccessedAPITypeReasons,
                                                forKey: entry.NSPrivacyAccessedAPIType))
            }
            return result
        }

        XCTAssertEqual(try reasons(in: app), [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1", "1C8F.1"],
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["3B52.1"]
        ])
        XCTAssertEqual(try reasons(in: widget), [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["1C8F.1"]
        ])
    }
}
