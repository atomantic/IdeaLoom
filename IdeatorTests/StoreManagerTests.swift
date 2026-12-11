import XCTest
@testable import Ideator

@MainActor
final class StoreManagerTests: XCTestCase {
    private var manager: StoreManager!

    override func setUp() {
        super.setUp()
        manager = StoreManager.shared
    }

    func testIsPurchasedOrFree_coreIsFree() {
        XCTAssertTrue(manager.isPurchasedOrFree("core"), "Core pack should always be free")
    }

    func testProductId_convertsHyphensToperiods() {
        let pid = manager.productId(for: "creative-writing")
        XCTAssertEqual(pid, "net.shadowpuppet.ideator.pack.creative.writing")
    }

    func testProductId_corePackFormat() {
        let pid = manager.productId(for: "core")
        XCTAssertEqual(pid, "net.shadowpuppet.ideator.pack.core")
    }

    func testProductId_multiHyphenPack() {
        let pid = manager.productId(for: "tech-startup")
        XCTAssertEqual(pid, "net.shadowpuppet.ideator.pack.tech.startup")
    }

    func testIsGrandfathered_unknownPackReturnsFalse() {
        XCTAssertFalse(manager.isGrandfathered("nonexistent-pack"))
    }

    func testRedeemPromoCode_invalidCodeReturnsFalse() {
        XCTAssertFalse(manager.redeemPromoCode("not-a-real-code"))
    }

    func testRedeemPromoCode_emptyStringReturnsFalse() {
        XCTAssertFalse(manager.redeemPromoCode(""))
    }

    func testProductForUnknownPackIsUnavailable() {
        XCTAssertNil(manager.product(for: "not-a-bundled-pack"))
    }

    func testVerifiedTransactionRefreshesAvailablePromptsAndRevocationRemovesThem() throws {
        let id = "creative-writing"
        let product = manager.productId(for: id)
        let service = PromptService.shared
        try XCTSkipIf(manager.isPurchasedOrFree(id), "Test requires a locked pack")
        try XCTSkipUnless(PackManager.shared.allPacks.contains { $0.id == id && $0.isEnabled })
        func includesPack() -> Bool {
            service.getPrompts().contains { $0.flexibleCategory.packId == id }
        }
        XCTAssertFalse(includesPack())
        manager.applyTransactionUpdate(productID: product, revoked: false)
        XCTAssertTrue(includesPack())
        manager.applyTransactionUpdate(productID: product, revoked: true)
        XCTAssertFalse(includesPack())
        XCTAssertTrue(manager.isPurchasedOrFree("core"))
    }
}
