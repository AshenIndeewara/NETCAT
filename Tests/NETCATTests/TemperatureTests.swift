import XCTest
@testable import NETCAT

final class TemperatureTests: XCTestCase {
    func testGroupingAndFilter() {
        XCTAssertEqual(TempGroup.of("pACC MTR Temp Sensor2"), .cpuPerformance)
        XCTAssertEqual(TempGroup.of("eACC MTR Temp Sensor0"), .cpuEfficiency)
        XCTAssertEqual(TempGroup.of("GPU MTR Temp Sensor1"), .gpu)
        XCTAssertEqual(TempGroup.of("ANE MTR Temp Sensor1"), .media)
        XCTAssertEqual(TempGroup.of("NAND CH0 temp"), .ssd)
        XCTAssertEqual(TempGroup.of("gas gauge battery"), .battery)
        XCTAssertEqual(TempGroup.of("PMU2 tdev4"), .board)
        XCTAssertEqual(TempGroup.of("PMGR SOC Die Temp Sensor0"), .chip)
        XCTAssertEqual(TempGroup.of("PMU tdie1"), .chip)
        XCTAssertFalse(TempReading.plausible(-21.8))
        XCTAssertFalse(TempReading.plausible(30.0))
        XCTAssertFalse(TempReading.plausible(400))
        XCTAssertTrue(TempReading.plausible(52.6))
    }

    func testCPUHotAndGroups() {
        let r = TempReading(sensors: [
            TempSensor(name: "pACC MTR Temp Sensor2", celsius: 66),
            TempSensor(name: "pACC MTR Temp Sensor3", celsius: 60),
            TempSensor(name: "eACC MTR Temp Sensor0", celsius: 50),
            TempSensor(name: "PMU tdie1", celsius: 70),
        ])
        XCTAssertEqual(r.cpuHot, 66)
        XCTAssertEqual(r.groups.first?.group, .cpuPerformance)
        XCTAssertEqual(r.groups.first?.stat, GroupStat(average: 63, max: 66))
        // Chips without per-cluster names fall back to die sensors.
        XCTAssertEqual(TempReading(sensors: [TempSensor(name: "PMU tdie1", celsius: 70)]).cpuHot, 70)
        XCTAssertNil(TempReading().cpuHot)
    }

    func testSMCDecoding() {
        XCTAssertEqual(SMC.fourCC("F0Ac"), 0x4630_4163)
        XCTAssertEqual(SMC.string(0x666C_7420), "flt ")
        let rpm = Float(1850.5).bitPattern
        let le = [UInt8(rpm & 0xFF), UInt8(rpm >> 8 & 0xFF), UInt8(rpm >> 16 & 0xFF), UInt8(rpm >> 24)]
        XCTAssertEqual(SMC.decode(("flt ", le)), 1850.5)
        XCTAssertEqual(SMC.decode(("fpe2", [0x1C, 0xE8])), 1850)   // Intel fixed point: 0x1CE8 / 4
        XCTAssertEqual(SMC.decode(("ui8 ", [2])), 2)
        XCTAssertNil(SMC.decode(("flt ", [1, 2])))
    }

    func testTempFormatting() {
        let d = UserDefaults.standard
        d.set(false, forKey: Pref.fahrenheit)
        XCTAssertEqual(Fmt.temp(58.4), "58°C")
        XCTAssertEqual(Fmt.temp(58.4, unit: false), "58°")
        d.set(true, forKey: Pref.fahrenheit)
        XCTAssertEqual(Fmt.temp(100), "212°F")
        d.removeObject(forKey: Pref.fahrenheit)
    }
}
