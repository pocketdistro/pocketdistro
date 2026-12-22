import StoreKitTest
import XCTest
@testable import LxTerm

/// The free trial and the purchase, against StoreKit's test store (Pro.storekit).
@MainActor
final class ProTests: XCTestCase {
    func testTrialThenPurchase() async throws {
        for k in ["proOwned", "proTry", "proTrialEnd", "proTrialEndTold"] { UserDefaults.standard.removeObject(forKey: k) }
        let store = try SKTestSession(configurationFileNamed: "Pro")
        store.resetToDefaultState(); store.clearTransactions(); store.disableDialogs = true
        let pro = Pro()
        await pro.load()
        XCTAssertEqual(pro.product?.id, Pro.productID)
        XCTAssertEqual(pro.trial?.price, 0)
        XCTAssertFalse(pro.unlocked)
        XCTAssertFalse(pro.trialEnded)

        await pro.startTrial()
        XCTAssertTrue(pro.unlocked); XCTAssertFalse(pro.owned)
        XCTAssertEqual(pro.trialDaysLeft, 3)
        XCTAssertTrue(Pro().unlocked, "the next launch, before the App Store answers")

        // four days later: this launch goes on, the next one is locked and says so once
        pro.setTrial(from: Date().addingTimeInterval(-4 * 86_400))
        XCTAssertTrue(pro.unlocked)
        let later = Pro()
        XCTAssertFalse(later.unlocked); XCTAssertTrue(later.trialEnded)
        XCTAssertTrue(later.tellTrialEnded()); XCTAssertFalse(later.tellTrialEnded())

        await later.load()
        await later.buy()
        XCTAssertTrue(later.owned); XCTAssertTrue(later.unlocked); XCTAssertFalse(later.trialEnded)
        XCTAssertTrue(Pro().unlocked)
        for k in ["proOwned", "proTrialEnd", "proTrialEndTold"] { UserDefaults.standard.removeObject(forKey: k) }
    }
}
