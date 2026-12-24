// Messages built in model code (not view literals) after they moved to
// String(localized:). The scheme runs tests in English, so these pin the
// English wording; LocalizationCatalogTests covers the Thai side.

import XCTest
@testable import OLIV

final class LocalizedMessagesTests: XCTestCase {
    func testCooldownIsWholeSecondsWithASingular() {
        XCTAssertEqual(OLIVAPIError.cooldown(0.2).errorDescription, "The server asked for a pause. Try again in 1 second.")
        XCTAssertEqual(OLIVAPIError.cooldown(29.1).errorDescription, "The server asked for a pause. Try again in 30 seconds.")
    }

    func testCooldownSurvivesAHugeRetryAfter() {
        // Retry-After: 18446744073709551615 must not trap converting to Int.
        let huge = OLIVAPIClient.retryAfter("18446744073709551615", now: Date())
        let message = OLIVAPIError.cooldown(huge).errorDescription ?? ""
        XCTAssertTrue(message.hasPrefix("The server asked for a pause. Try again in 999") && message.hasSuffix("999 seconds."), message)
        XCTAssertNotNil(OLIVAPIError.cooldown(.infinity).errorDescription)
    }

    func testSupportReportStaysEnglish() {
        XCTAssertEqual(LastDictationStats(chars: 5, sttSeconds: 0.3, cleanupSeconds: 0.2).summary, "0.5s · 5 chars")
    }

    func testWrongResultReportNamesTheEngineInEnglish() {
        // The GitHub issue is read by maintainers: its engine field is English
        // on a Thai Mac too, and keeps the id.
        XCTAssertEqual(ResultReport.engineLabel(OLIVAPIClient.engineID), "Server · OLIV API")
        XCTAssertEqual(ResultReport.engineLabel(X1Profile.turboID), "On-device · OLIV X1")
        XCTAssertEqual(ResultReport.engineLabel("something-else"), "Unknown engine (something-else)")
    }

    func testModeBadgesAndVoiceEditNotices() {
        XCTAssertEqual(DictationMode.dictate.listeningLabel, "Listening")
        XCTAssertEqual(DictationMode.translate.listeningLabel, "Listening · Thai → English")
        XCTAssertEqual(DictationMode.command.listeningLabel, "Say what to change")
        XCTAssertEqual(DictationMode.translate.processingLabel, "Translating…")
        XCTAssertEqual(VoiceEditRunner.failedNotice("tooLong").text,
                       "That selection is too long — select up to \(2000.formatted()) characters")
        let th = Locale(identifier: "th")
        XCTAssertEqual(String(localized: LocalizedStringResource("Listening · Thai → English", locale: th, bundle: .main)),
                       "กำลังฟัง · ไทย → อังกฤษ")
    }
}
