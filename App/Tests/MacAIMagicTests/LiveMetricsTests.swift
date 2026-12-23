import XCTest
@testable import MacAIMagic

/// The speed gauge counts every engine and every slot: the Studio writes on two engines, several answers at once.
final class LiveMetricsTests: XCTestCase {
    /// Past 2^31 the counter looks negative; that stopped the app on a Mac that is up for months.
    func testAProcessorCounterPastItsSignBit() {
        XCTAssertEqual(LiveMetrics.ticks(integer_t(bitPattern: 3_000_000_000)), 3_000_000_000)
        XCTAssertEqual(LiveMetrics.ticks(7), 7)
    }

    func testEverySlotThatWritesCounts() {
        let slots: [[String: Any]] = [
            ["id": 0, "is_processing": true, "next_token": [["n_decoded": 120]]],
            ["id": 1, "is_processing": false, "next_token": [["n_decoded": 999]]],
            ["id": 2, "is_processing": true, "next_token": [["n_decoded": 40]]],
            ["id": 3, "is_processing": true, "next_token": [["n_decoded": 7]]],
        ]
        XCTAssertEqual(LiveMetrics.decoding(slots, port: 8082), ["8082/0": 120, "8082/2": 40, "8082/3": 7])
    }

    func testStreamedTokensCountOnlyForAnEngineWithoutItsOwnCount() {
        // the team engine (8080) and the Studio's (8082) count themselves; Splash on 8090 does not
        let streamed = [8080: 30, 8082: 20, 8090: 10, 0: 5]
        XCTAssertEqual(LiveMetrics.rate(engine: 100, streamed: streamed, counted: [8080, 8082], dt: 0.5), 120)
        XCTAssertEqual(LiveMetrics.rate(engine: nil, streamed: streamed, counted: [], dt: 0.5), 130, "no engine counts: all streamed")
        XCTAssertEqual(LiveMetrics.rate(engine: 0, streamed: [8090: 10], counted: [8082], dt: 1), 10, "Splash writes while the Studio's engine is idle")
    }
}
