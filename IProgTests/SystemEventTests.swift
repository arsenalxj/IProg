import XCTest
@testable import IProg

final class SystemEventTests: XCTestCase {
    func testInitialAndEquivalentProxyNotificationsAreSilent() {
        var baseline = ChangeBaseline<NSDictionary>()
        let first: NSDictionary = ["HTTPEnable": 1, "ExceptionsList": ["localhost"]]
        let equal: NSDictionary = ["ExceptionsList": ["localhost"], "HTTPEnable": 1]
        let changed: NSDictionary = ["HTTPEnable": 1, "ExceptionsList": ["localhost", "*.local"]]
        XCTAssertFalse(baseline.changed(to: first))
        XCTAssertFalse(baseline.changed(to: equal))
        XCTAssertTrue(baseline.changed(to: changed))
        XCTAssertFalse(baseline.changed(to: changed))
        XCTAssertTrue(baseline.changed(to: [:]))
    }
}
