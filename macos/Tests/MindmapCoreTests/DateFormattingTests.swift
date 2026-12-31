import Foundation
import XCTest
@testable import MindmapCore

/// Cached formatters and the own timestamp code against newly created Foundation formatters.
final class DateFormattingTests: XCTestCase {
    private func reference(_ format: String, _ date: Date, locale: String = "de_DE") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    func testTimestampMatchesFoundationFormatter() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)

        var times: [Double] = [
            0, 0.0004, 0.0005, 0.9994, 0.9995, 0.99951, 0.99949, 1.0005, 951_782_400, 951_868_799.9995,
            1_709_164_800, 1_709_251_199.9996, 1_798_761_599.9994, 1_798_761_599.9995, 1_798_761_600,
            4_107_542_400, 32_503_680_000, 253_402_300_799.4, 253_402_300_800, -0.0004, -0.0005, -1, -86_400.25, -1_000_000_000
        ]
        var rng = SeededGenerator(seed: 51)
        for _ in 0..<4_000 {
            let second = Double(Int.random(in: 0..<4_200_000_000, using: &rng))
            times.append(second + Double.random(in: 0..<1, using: &rng))
            // Right at the point where rounding changes the last digit
            times.append(second + (Double(Int.random(in: 0..<1000, using: &rng)) + 0.5) / 1000)
            times.append(second + 0.9995)
        }
        for time in times {
            for date in [Date(timeIntervalSince1970: time), Date(timeIntervalSinceReferenceDate: time)] {
                XCTAssertEqual(MindmapIdentifiers.isoTimestamp(from: date), formatter.string(from: date), "\(time)")
            }
        }
    }

    func testTimestampsAreReadBackWithAndWithoutFraction() {
        XCTAssertEqual(MindmapIdentifiers.parseISOTimestamp("2026-12-31T12:00:00.250Z")?.timeIntervalSince1970, 1_798_718_400.25)
        XCTAssertEqual(MindmapIdentifiers.parseISOTimestamp("2026-12-31T12:00:00Z")?.timeIntervalSince1970, 1_798_718_400)
        XCTAssertNil(MindmapIdentifiers.parseISOTimestamp("gestern"))
    }

    func testCachedFormattersFollowTheTimeZone() throws {
        let before = NSTimeZone.default
        defer { NSTimeZone.default = before }

        let iso = "2026-06-30T22:30:00.000Z"
        let date = try XCTUnwrap(MindmapIdentifiers.parseISOTimestamp(iso))
        var times: Set<String> = []
        for name in ["Europe/Berlin", "America/New_York", "Asia/Tokyo", "Europe/Berlin"] {
            NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: name))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = NSTimeZone.default
            let muchLater = date.addingTimeInterval(40 * 86_400)

            XCTAssertEqual(MindmapIdentifiers.formatGermanTime(date), reference("HH:mm", date), name)
            XCTAssertEqual(MindmapIdentifiers.formatGermanDateTime(iso), reference("dd.MM.yyyy, HH:mm", date), name)
            XCTAssertEqual(MindmapIdentifiers.formatGermanShortDate(date), reference("dd.MM.", date), name)
            XCTAssertEqual(
                MindmapIdentifiers.formatGermanMoment(iso, now: muchLater, calendar: calendar),
                reference("dd.MM.yyyy, HH:mm", date), name
            )
            XCTAssertEqual(
                MindmapIdentifiers.formatGermanMoment(iso, now: date, calendar: calendar),
                "heute, \(reference("HH:mm", date))", name
            )
            XCTAssertEqual(
                VersionCompare.formatGermanDay(iso, now: muchLater, calendar: calendar),
                reference("EEEE, dd.MM.yyyy", date), name
            )
            XCTAssertEqual(
                ImportExport.backupZipFileName(date: date),
                "Mindmap-Sicherung \(reference("yyyy-MM-dd", date, locale: "en_US_POSIX")).zip", name
            )
            times.insert(MindmapIdentifiers.formatGermanTime(date))
        }
        XCTAssertEqual(times.count, 3)
    }

    func testFormattersWorkOnSeveralThreads() {
        let date = Date(timeIntervalSince1970: 1_798_718_400)
        let expected = reference("HH:mm", date)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            XCTAssertEqual(MindmapIdentifiers.formatGermanTime(date), expected)
        }
    }
}
