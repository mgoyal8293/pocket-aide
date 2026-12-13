import XCTest
@testable import Aide

final class SpeechLogicTests: XCTestCase {
    private let supported: Set<String> = ["en-US", "en_IN", "en-CA", "en-GB", "fr-FR", "hi-IN"]

    // MARK: Stop and send

    func testEmptyTranscriptSendsNothing() {
        XCTAssertNil(SpeechSend.message(from: ""))
        XCTAssertNil(SpeechSend.message(from: "   \n "))
    }

    func testTranscriptIsSentTrimmed() {
        XCTAssertEqual(SpeechSend.message(from: "  remind me to call mom at 6  "), "remind me to call mom at 6")
    }

    func testHeardWordsFollowWhatWasTyped() {
        XCTAssertEqual(SpeechSend.combined(typed: "", heard: "what's due today"), "what's due today")
        XCTAssertEqual(SpeechSend.combined(typed: "remind me", heard: "to pay hydro"), "remind me to pay hydro")
        XCTAssertEqual(SpeechSend.combined(typed: "remind me ", heard: ""), "remind me")
        XCTAssertNil(SpeechSend.message(from: SpeechSend.combined(typed: " ", heard: "")))
    }

    func testSilenceEndsListeningAfterAboutTwoSeconds() {
        XCTAssertEqual(ListeningTiming.silenceAfterSpeech, .seconds(2))
    }

    // MARK: Locale

    func testPhonesOwnEnglishRegionIsUsed() {
        XCTAssertEqual(SpeechLocale.choose(current: Locale(identifier: "en_IN"), preferredLanguages: ["en-IN"], supported: supported), "en-IN")
        XCTAssertEqual(SpeechLocale.choose(current: Locale(identifier: "en_CA"), preferredLanguages: ["en-CA"], supported: supported), "en-CA")
    }

    func testEnglishFromTheLanguageListWhenThePhoneIsNotInEnglish() {
        XCTAssertEqual(SpeechLocale.choose(current: Locale(identifier: "hi_IN"), preferredLanguages: ["hi-IN", "en-IN"], supported: supported), "en-IN")
    }

    func testFallsBackToUSEnglish() {
        XCTAssertEqual(SpeechLocale.choose(current: Locale(identifier: "fr_FR"), preferredLanguages: ["fr-FR"], supported: supported), "en-US")
        // An English region the recognizer does not support.
        XCTAssertEqual(SpeechLocale.choose(current: Locale(identifier: "en_ZZ"), preferredLanguages: ["en"], supported: supported), "en-US")
    }

    // MARK: Denied permissions

    func testDeniedMicrophoneSaysWhereToTurnItOn() {
        let line = SpeechProblemText.microphone(.denied) ?? ""
        XCTAssertTrue(line.contains("Settings > Privacy & Security > Microphone > Friday"), line)
        XCTAssertTrue(line.contains("type"), line)
        XCTAssertFalse(line.contains("\n"))
    }

    func testDeniedSpeechRecognitionSaysWhereToTurnItOn() {
        let line = SpeechProblemText.speechRecognition(.denied) ?? ""
        XCTAssertTrue(line.contains("Settings > Privacy & Security > Speech Recognition > Friday"), line)
        XCTAssertTrue(line.contains("type"), line)
        XCTAssertFalse(line.contains("\n"))
    }

    func testRestrictedPermissionsSaySo() {
        XCTAssertTrue(SpeechProblemText.microphone(.restricted)?.contains("restricted") ?? false)
        XCTAssertTrue(SpeechProblemText.speechRecognition(.restricted)?.contains("restricted") ?? false)
    }

    func testGrantedPermissionsShowNothing() {
        XCTAssertNil(SpeechProblemText.microphone(.granted))
        XCTAssertNil(SpeechProblemText.speechRecognition(.granted))
    }

    func testNoOnDeviceModelSaysItWillNotListen() {
        let line = SpeechProblemText.noOnDevice("en-IN")
        XCTAssertTrue(line.contains("en-IN"), line)
        XCTAssertTrue(line.contains("won't listen"), line)
    }
}
