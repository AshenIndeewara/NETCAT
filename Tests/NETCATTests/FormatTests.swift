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

    func testLatencyTargetNormalize() {
        XCTAssertEqual(LatencyTarget.normalize(" Google.com "), "google.com")
        XCTAssertEqual(LatencyTarget.normalize("https://www.example.com/path?q=1"), "www.example.com")
        XCTAssertEqual(LatencyTarget.normalize("example.com:8443"), "example.com")
        XCTAssertEqual(LatencyTarget.normalize("8.8.8.8"), "8.8.8.8")
        XCTAssertEqual(LatencyTarget.normalize("[2606:4700:4700::1111]"), "2606:4700:4700::1111")
        XCTAssertEqual(LatencyTarget.urlHost("2606:4700:4700::1111"), "[2606:4700:4700::1111]")
        for bad in ["", "-c 1000 x.com", "localhost", "a..com", "exa mple.com", "-x.com", "x.com; rm -rf /", "ex_ample.com"] {
            XCTAssertNil(LatencyTarget.normalize(bad), bad)
        }
    }

    func testHexColorRoundTrip() {
        XCTAssertEqual(Color(hex: "#FF2D55")?.hexString, "#FF2D55")
        XCTAssertNil(Color(hex: "nope"))
    }
}
