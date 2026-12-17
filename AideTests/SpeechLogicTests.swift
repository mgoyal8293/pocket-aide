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

    func testAPauseBetweenReportsTellsAStartOverFromARevision() {
        // One short word, a pause, another: only when they arrived can tell.
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("Milk", at: 0.4)
        spoken.hear("eggs", at: 2.9)
        XCTAssertEqual(spoken.text, "Milk eggs")
        // The same word heard again more clearly a moment later: a revision.
        var revised = Dictation(draft: "", cursor: nil)
        revised.hear("Mink", at: 0.4)
        revised.hear("Milk", at: 0.6)
        XCTAssertEqual(revised.text, "Milk")
    }

    // MARK: Each spoken line once (his report: "it typed the same line twice")

    // How the Speech framework reports, from Apple's documentation and developer forum reports:
    // partial results repeat the words so far, growing; their word times are not accurate until
    // a result is final; after a pause of about one to two seconds on-device recognition starts
    // over with only the new words and no final result in between; a final result may hold every
    // word or be empty; and one may arrive again as listening stops.

    func testALineThatGrowsAfterAShortPauseIsTypedOnce() {
        // The phone path before the fix: the second report's first-word time was more than a
        // second after the first's - not accurate in partial results - and the line was kept and
        // typed again. A line that only grows is never a start over, whatever the gap.
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("it typed the", at: 0.3)
        spoken.hear("it typed the same line", at: 0.6)
        spoken.hear("it typed the same line twice", at: 1.9)
        XCTAssertEqual(spoken.text, "it typed the same line twice")
    }

    func testPartialsThenAFinalThenTheSameFinalOnStopTypeTheLineOnce() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("remind me", at: 0.2)
        spoken.hear("remind me to call the bank", at: 0.7)
        spoken.hear("Remind me to call the bank.", at: 2.0)
        spoken.hear("Remind me to call the bank.", at: 2.1)
        XCTAssertEqual(spoken.text, "Remind me to call the bank.")
        XCTAssertNil(spoken.stopped(sendsWhenDone: false).send)
    }

    func testAPauseThatStartsOverWithTheSameFirstWordsLosesNothing() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("remind me to buy milk", at: 1.0)
        spoken.hear("remind me", at: 3.0)
        spoken.hear("remind me to", at: 3.2)
        spoken.hear("remind me to call mom", at: 3.6)
        XCTAssertEqual(spoken.text, "remind me to buy milk remind me to call mom")
    }

    func testAFinalHoldingTheWordsFromBeforeAndAfterThePauseIsNotAddedToThem() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("buy milk", at: 0.5)
        spoken.hear("and eggs", at: 2.5)
        XCTAssertEqual(spoken.text, "buy milk and eggs")
        spoken.hear("Buy milk and eggs.", at: 2.8)
        spoken.hear("Buy milk and eggs.", at: 3.0)
        XCTAssertEqual(spoken.text, "Buy milk and eggs.")
    }

    func testAnEmptyFinalAfterAPauseTakesNothingAway() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("call Raju", at: 0.4)
        spoken.hear("about the plumber", at: 2.4)
        spoken.hear("", at: 4.0)
        XCTAssertEqual(spoken.text, "call Raju about the plumber")
    }

    func testARevisionAfterAPauseIsNotTypedTwice() {
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("I need", at: 0.3)
        spoken.hear("Hi need milk", at: 1.5)
        XCTAssertEqual(spoken.text, "Hi need milk")
    }

    func testTheRecognizersFirstWordTimeIsNotWhatDecides() {
        // The phone path before the fix: a growing line whose reported first-word time jumped by
        // more than a second (partial results' times are not accurate) was kept and typed again.
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear(SpeechReport(text: "it typed the", firstWordTime: 0.0, arrived: 0.3))
        spoken.hear(SpeechReport(text: "it typed the same line", firstWordTime: 0.0, arrived: 0.6))
        spoken.hear(SpeechReport(text: "it typed the same line twice", firstWordTime: 1.4, arrived: 0.9))
        XCTAssertEqual(spoken.text, "it typed the same line twice")
    }

    func testAShorterRevisionAfterAPauseIsNotTypedTwice() {
        // "five thirty" becomes "5:30" a second later: fewer words, the same line.
        var spoken = Dictation(draft: "", cursor: nil)
        spoken.hear("remind me at five", at: 0.4)
        spoken.hear("remind me at five thirty", at: 0.8)
        spoken.hear("Remind me at 5:30.", at: 1.9)
        XCTAssertEqual(spoken.text, "Remind me at 5:30.")
        // Words merged ("e mail" to "email") after a pause.
        var merged = Dictation(draft: "", cursor: nil)
        merged.hear("send the e mail to Raju", at: 0.5)
        merged.hear("Send the email to Raju.", at: 1.6)
        XCTAssertEqual(merged.text, "Send the email to Raju.")
        // Only the last word dropped after a pause: a revision.
        var dropped = Dictation(draft: "", cursor: nil)
        dropped.hear("call the bank at", at: 0.5)
        dropped.hear("call the bank", at: 1.5)
        XCTAssertEqual(dropped.text, "call the bank")
        // The old line's first words alone after a pause: a start over, nothing lost.
        var again = Dictation(draft: "", cursor: nil)
        again.hear("remind me to buy milk", at: 0.5)
        again.hear("remind me to", at: 2.5)
        again.hear("remind me to call mom", at: 2.9)
        XCTAssertEqual(again.text, "remind me to buy milk remind me to call mom")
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
