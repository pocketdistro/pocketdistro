import StoreKitTest
import XCTest
@testable import LxTerm

/// The free trial and the purchase, against StoreKit's test store (Pro.storekit).
@MainActor
final class ProTests: XCTestCase {
    private let keys = ["proOwned", "proPlace", "proTrialEnd", "proTrialEndTold"]
    private func clean() { for k in keys { UserDefaults.standard.removeObject(forKey: k) } }

    /// What the trial's date means, without a store.
    func testTrialDays() {
        clean(); defer { clean() }
        let pro = Pro()
        XCTAssertFalse(pro.owned); XCTAssertFalse(pro.trialOn); XCTAssertFalse(pro.trialEnded); XCTAssertFalse(pro.tellTrialEnded())
        pro.setTrial(from: Date())
        XCTAssertTrue(pro.trialOn); XCTAssertTrue(pro.unlocked); XCTAssertFalse(pro.owned)
        XCTAssertEqual(pro.trialDaysLeft, 3)
        XCTAssertTrue(Pro().unlocked, "the next launch, before the App Store answers")
        // four days later: this launch goes on, the next one is locked and says so once
        pro.setTrial(from: Date().addingTimeInterval(-4 * 86_400))
        XCTAssertTrue(pro.trialOn)
        let later = Pro()
        XCTAssertFalse(later.trialOn); XCTAssertTrue(later.trialEnded); XCTAssertFalse(later.unlocked)
        XCTAssertTrue(later.tellTrialEnded()); XCTAssertFalse(later.tellTrialEnded())
    }

    /// What was bought or tried in TestFlight does not count in the App Store's version, and the other way round.
    func testOtherPlace() {
        clean(); defer { clean() }
        Pro().setTrial(from: Date())
        XCTAssertTrue(Pro().trialOn)
        UserDefaults.standard.set("elsewhere", forKey: "proPlace")
        let pro = Pro()
        XCTAssertFalse(pro.trialOn); XCTAssertNil(pro.trialEnd); XCTAssertFalse(pro.unlocked)
    }

    func testPurchase() async throws {
        clean(); defer { clean() }
        let store = try SKTestSession(configurationFileNamed: "Pro")
        store.resetToDefaultState(); store.clearTransactions(); store.disableDialogs = true
        let pro = Pro()
        await pro.load()
        // (the test store's price is 9.99; Apple's own answers in some simulators and asks for an account)
        guard let p = pro.product, p.price == Decimal(string: "9.99") else { throw XCTSkip("not the test store: \(pro.product?.displayPrice ?? "no product")") }
        XCTAssertEqual(pro.trial?.price, 0)
        await pro.startTrial()
        XCTAssertTrue(pro.trialOn); XCTAssertFalse(pro.owned)
        await pro.buy()
        XCTAssertTrue(pro.owned); XCTAssertTrue(pro.unlocked)
        XCTAssertTrue(Pro().unlocked)
    }
}
