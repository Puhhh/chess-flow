import XCTest
@testable import ChessFlowApp

final class StatisticsPercentageTests: XCTestCase {
    @MainActor
    func testBandsAtAllThresholds() async {
        let cases: [(Int, StatisticsPercentage.Band)] = [
            (0, .red), (5099, .red), (5100, .orange), (7499, .orange),
            (7500, .yellow), (8899, .yellow), (8900, .green), (10000, .green)
        ]
        for (basisPoints, band) in cases {
            let percent = StatisticsPercentage(rate: Decimal(basisPoints) / 10000)
            XCTAssertEqual(percent.band, band, "Input: \(basisPoints) basis points")
        }
    }

    @MainActor
    func testDisplayedPercentageDoesNotCrossBandThreshold() async {
        let percent = StatisticsPercentage(rate: Decimal(749999) / 1000000)
        XCTAssertEqual(percent.band, .orange)
        XCTAssertEqual(percent.displayedRate, Decimal(7499) / 10000)
    }
}
