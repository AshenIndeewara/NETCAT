import SwiftUI
import XCTest
@testable import NETCAT

final class FormatTests: XCTestCase {
    func testRateBytesAndBits() {
        UserDefaults.standard.set(Units.bytes.rawValue, forKey: Pref.units)
        XCTAssertEqual(Fmt.rate(2_400_000), "2.4 MB/s")
        XCTAssertEqual(Fmt.rate(512), "512 B/s")
        UserDefaults.standard.set(Units.bits.rawValue, forKey: Pref.units)
        XCTAssertEqual(Fmt.rate(2_500_000), "20.0 Mbps")
        XCTAssertEqual(MenuBarLabel.short(125_000), "1.0M")
        UserDefaults.standard.removeObject(forKey: Pref.units)
    }

    func testHexColorRoundTrip() {
        XCTAssertEqual(Color(hex: "#FF2D55")?.hexString, "#FF2D55")
        XCTAssertNil(Color(hex: "nope"))
    }
}
