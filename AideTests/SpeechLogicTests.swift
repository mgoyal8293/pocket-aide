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

    // MARK: The mic types only

    func testSpokenWordsFollowWhatWasTypedAndAreNeverSent() {
        var spoken = Dictation(draft: "remind me", cursor: nil)
        spoken.hear("to pay hydro")
        XCTAssertEqual(spoken.text, "remind me to pay hydro")
        let done = spoken.stopped(sendsWhenDone: false)
        XCTAssertEqual(done.box, "remind me to pay hydro")
        XCTAssertNil(done.send, "The mic in the box only types")
    }

    func testOnlyTheActionButtonsListeningSends() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("what's due today")
        XCTAssertEqual(spoken.stopped(sendsWhenDone: true).send, "what's due today")
        XCTAssertNil(Dictation(draft: " ", cursor: nil).stopped(sendsWhenDone: true).send, "Nothing heard, nothing sent")
    }

    func testNothingHeardLeavesTheBoxExactlyAsItWas() {
        let spoken = Dictation(draft: "call Raju ", cursor: nil)
        XCTAssertEqual(spoken.text, "call Raju ")
        XCTAssertNil(spoken.stopped(sendsWhenDone: false).send)
    }

    func testWordsGoInAtTheCursor() {
        var spoken = Dictation(draft: "Call Raju tomorrow", cursor: 10)
        spoken.hear("about the plumber")
        XCTAssertEqual(spoken.text, "Call Raju about the plumber tomorrow")
        XCTAssertEqual(spoken.cursorAfterWords, "Call Raju about the plumber".utf16.count)

        var atStart = Dictation(draft: "at 5", cursor: 0)
        atStart.hear("remind me to call mom")
        XCTAssertEqual(atStart.text, "remind me to call mom at 5")

        var beforeAComma = Dictation(draft: "Milk, eggs", cursor: 4)
        beforeAComma.hear("and bread")
        XCTAssertEqual(beforeAComma.text, "Milk and bread, eggs")
    }

    func testACursorPastTheEndOrInsideAnEmojiIsSafe() {
        var past = Dictation(draft: "hi", cursor: 99)
        past.hear("there")
        XCTAssertEqual(past.text, "hi there")
        // "👍" is two UTF-16 units; a cursor between them moves after it.
        var emoji = Dictation(draft: "👍ok", cursor: 1)
        emoji.hear("fine")
        XCTAssertEqual(emoji.text, "👍 fine ok")
    }

    func testWordsFromBeforeAPauseAreKeptWhenTheRecognizerStartsOver() {
        // His words: "the old message is erased and only after is typed".
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("on mic press it should type only")
        spoken.hear("on mic press it should type only, no auto send,")
        spoken.hear("as If I am thinking,")
        XCTAssertEqual(spoken.text, "on mic press it should type only, no auto send, as If I am thinking,")
        spoken.hear("as If I am thinking, the old message")
        XCTAssertEqual(spoken.text, "on mic press it should type only, no auto send, as If I am thinking, the old message")
    }

    func testAStartOverWithTheSameFirstWordStillKeepsTheWordsBefore() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("remind me to buy milk")
        spoken.hear("remind")
        spoken.hear("remind me at 6")
        XCTAssertEqual(spoken.text, "remind me to buy milk remind me at 6")
    }

    func testTheRecognizersTimesTellAStartOverFromARevision() {
        // One short word, a pause, another: only the times can tell.
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("Milk", startsAt: 0.4)
        spoken.hear("eggs", startsAt: 2.9)
        XCTAssertEqual(spoken.text, "Milk eggs")
        // The same first word said at the same moment, heard again more clearly: a revision.
        var revised = Dictation(draft: "", cursor: nil)
        revised.hear("Mink", startsAt: 0.4)
        revised.hear("Milk", startsAt: 0.45)
        XCTAssertEqual(revised.text, "Milk")
    }

    func testARevisionOfTheSameWordsIsNotAStartOver() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("I need")
        spoken.hear("Hi need milk")
        XCTAssertEqual(spoken.text, "Hi need milk")
        XCTAssertFalse(Dictation.startedOver(previous: "remind me to call", next: "remind me"))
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
