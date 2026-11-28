import AppKit
import XCTest
@testable import iScreenBarControl

@MainActor
final class AssetCatalogTests: XCTestCase {
    func testBundleMetadataMatchesSpec() {
        XCTAssertEqual(Bundle.main.bundleIdentifier, "com.aix4u.iscreenbarcontrol")
        let isAgent = Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool
        XCTAssertEqual(isAgent, true)
    }

    func testMenuBarTemplateIconsLoadFromAssetCatalog() {
        for name in ["MenuBarIconOn", "MenuBarIconOff", "MenuBarIconDisconnected"] {
            let image = NSImage(named: NSImage.Name(name))
            XCTAssertNotNil(image, "Missing asset \(name)")
            XCTAssertEqual(image?.isTemplate, true, "\(name) must render as template image")
            XCTAssertEqual(image?.size, NSSize(width: 18, height: 18), "\(name) must be 18x18pt")
        }
    }

    func testAppIconLoads() {
        XCTAssertNotNil(NSImage(named: NSImage.Name("AppIcon")))
    }
}
