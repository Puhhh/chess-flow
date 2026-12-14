import Foundation
import XCTest
@testable import ChessDomain

final class DomainTests: XCTestCase {
    func testScoreIsPointsShareAndAccuracyKeepsDenominator() throws {
        let score = TrainingResult.score(1.5, total: 5)
        try score.validate()
        XCTAssertEqual(score.fraction, 0.3)
        XCTAssertTrue(score.display.contains("Доля очков"))
        let correct = TrainingResult.correct(8, attempted: 14)
        try correct.validate()
        XCTAssertEqual(try XCTUnwrap(correct.fraction), 8.0 / 14, accuracy: 0.000001)
        XCTAssertTrue(correct.display.contains("Точность"))
    }

    func testRejectsInvalidAndNonfiniteMeasurements() {
        let invalid: [TrainingResult] = [.count(-1), .score(-1, total: 5),
            .score(6, total: 5), .score(0, total: 0), .score(.nan, total: 5),
            .correct(15, attempted: 14), .correct(-1, attempted: 14),
            .correct(0, attempted: 0), .percentageOnly(101), .percentageOnly(.infinity)]
        for result in invalid { XCTAssertThrowsError(try result.validate(), "\(result)") }
    }

    func testZeroUnknownAndPercentageAreDistinct() throws {
        try TrainingResult.count(0).validate()
        try TrainingResult.correct(0, attempted: 10).validate()
        XCTAssertEqual(TrainingResult.correct(0, attempted: 10).fraction, 0)
        XCTAssertNil(TrainingResult.unknown.fraction)
        XCTAssertNil(TrainingResult.rawUnmapped("+").fraction)
        XCTAssertNotEqual(TrainingResult.unknown.display, TrainingResult.count(0).display)
        XCTAssertEqual(TrainingResult.percentageOnly(30).fraction, 0.3)
        XCTAssertNil(TrainingResult.percentageOnly(30).attempts)
    }

    func testRatingsRemainAttributedAndSetupValidates() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var profile = try PlayerProfile(budgetMinutes: 150, timeZoneID: "Europe/Moscow", ratings: [
            Rating(provider: .chessCom, value: 1458, recordedAt: date, source: .user),
            Rating(provider: .lichess, value: 1800, recordedAt: date, source: .provider)])
        XCTAssertEqual(profile.ratings.filter { $0.provider == .chessCom }.map(\.value), [1458])
        XCTAssertEqual(profile.ratings.filter { $0.provider == .lichess }.map(\.value), [1800])
        XCTAssertEqual(profile.baseSeconds, 600)
        XCTAssertEqual(profile.incrementSeconds, 0)
        profile.budgetMinutes = 119
        XCTAssertThrowsError(try profile.validate())
        XCTAssertThrowsError(try PlayerProfile(budgetMinutes: 181, timeZoneID: "Europe/Moscow"))
        XCTAssertThrowsError(try PlayerProfile(budgetMinutes: 120, timeZoneID: "bogus"))
    }

    func testLegacyProfileAndCustomControlDecodeUsingExistingKeys() throws {
        let decoder = JSONDecoder()
        let legacy = Data(#"{"budgetMinutes":120,"timeZoneID":"UTC","ratings":[],"baseSeconds":600,"incrementSeconds":0}"#.utf8)
        try decoder.decode(PlayerProfile.self, from: legacy).validate()

        let custom = Data(#"{"budgetMinutes":127,"timeZoneID":"Europe/Moscow","ratings":[],"baseSeconds":900,"incrementSeconds":10}"#.utf8)
        let profile = try decoder.decode(PlayerProfile.self, from: custom)
        try profile.validate()
        XCTAssertEqual(try decoder.decode(PlayerProfile.self, from: JSONEncoder().encode(profile)), profile)

        let invalid = Data(#"{"budgetMinutes":120,"timeZoneID":"UTC","ratings":[],"baseSeconds":1,"incrementSeconds":1}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(PlayerProfile.self, from: invalid).validate())
    }

    func testDateUsesLocalCalendarAndRejectsImpossibleDays() throws {
        let instant = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(try LocalDay(date: instant, timeZoneID: "Europe/Moscow").value, "2023-11-15")
        XCTAssertEqual(try LocalDay(date: instant, timeZoneID: "America/Los_Angeles").value, "2023-11-14")
        XCTAssertThrowsError(try LocalDay("2026-02-30"))
        XCTAssertThrowsError(try LocalDay("2026-2-01"))
    }

    func testDecodedInvalidResultMustFailValidation() throws {
        let result = TrainingResult.score(9, total: 5)
        let decoded = try JSONDecoder().decode(TrainingResult.self, from: JSONEncoder().encode(result))
        XCTAssertThrowsError(try decoded.validate())
    }
}
