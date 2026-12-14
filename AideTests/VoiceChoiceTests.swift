import AVFoundation
import XCTest
@testable import Aide

final class VoiceChoiceTests: XCTestCase {
    private func voice(_ name: String, _ quality: VoiceQuality, _ gender: VoiceGender,
                       language: String = "en-US", id: String? = nil, personal: Bool = false) -> VoiceOption {
        VoiceOption(id: id ?? "com.apple.voice.\(quality).\(language).\(name)", name: name, language: language,
                    quality: quality, gender: gender, isPersonal: personal)
    }

    private let premiumFemale = VoiceOption(id: "pf", name: "Zoe", language: "en-US", quality: .premium, gender: .female)
    private let enhancedFemale = VoiceOption(id: "ef", name: "Ava", language: "en-US", quality: .enhanced, gender: .female)
    private let premiumMale = VoiceOption(id: "pm", name: "Evan", language: "en-US", quality: .premium, gender: .male)
    private let enhancedMale = VoiceOption(id: "em", name: "Tom", language: "en-US", quality: .enhanced, gender: .male)
    private let standardFemale = VoiceOption(id: "sf", name: "Samantha", language: "en-US", quality: .standard, gender: .female)

    // MARK: The order

    func testOrderIsPremiumFemaleThenEnhancedFemaleThenPremiumThenEnhancedThenStandard() {
        var installed = [standardFemale, enhancedMale, premiumMale, enhancedFemale, premiumFemale]
        let expected = ["pf", "ef", "pm", "em", "sf"]
        for id in expected {
            XCTAssertEqual(VoiceChoice.voice(from: installed, language: "en-US", saved: nil)?.id, id)
            installed.removeAll { $0.id == id }
        }
        XCTAssertNil(VoiceChoice.voice(from: installed, language: "en-US", saved: nil))
    }

    func testEnhancedFemaleBeatsPremiumMale() {
        let chosen = VoiceChoice.voice(from: [premiumMale, enhancedFemale], language: "en-US", saved: nil)
        XCTAssertEqual(chosen?.id, "ef")
    }

    func testStandardVoiceIsNeverChosenWhenABetterOneIsInstalled() {
        let unspecifiedEnhanced = voice("Nicky", .enhanced, .unspecified)
        let chosen = VoiceChoice.voice(from: [standardFemale, unspecifiedEnhanced], language: "en-US", saved: nil)
        XCTAssertEqual(chosen?.id, unspecifiedEnhanced.id)
    }

    func testListeningEnglishComesFirstWithinAStep() {
        let indian = voice("Isha", .premium, .female, language: "en-IN")
        let american = voice("Zoe", .premium, .female, language: "en-US")
        XCTAssertEqual(VoiceChoice.voice(from: [american, indian], language: "en-IN", saved: nil)?.id, indian.id)
        XCTAssertEqual(VoiceChoice.voice(from: [american, indian], language: "en_US", saved: nil)?.id, american.id)
    }

    func testAnyEnglishPremiumOrEnhancedBeatsAStandardVoiceInTheListeningEnglish() {
        let british = voice("Serena", .premium, .female, language: "en-GB")
        let indianStandard = voice("Rishi", .standard, .male, language: "en-IN")
        XCTAssertEqual(VoiceChoice.voice(from: [indianStandard, british], language: "en-IN", saved: nil)?.id, british.id)
    }

    func testStandardStepPrefersAFemaleVoice() {
        let standardMale = voice("Fred", .standard, .male)
        XCTAssertEqual(VoiceChoice.voice(from: [standardMale, standardFemale], language: "en-US", saved: nil)?.id, "sf")
    }

    func testOtherLanguagesPersonalAndNoveltyVoicesAreNotChosen() {
        let french = voice("Amelie", .premium, .female, language: "fr-CA")
        let personal = voice("Me", .premium, .female, personal: true)
        let novelty = voice("Bubbles", .standard, .female, id: "com.apple.speech.synthesis.voice.Bubbles")
        let eloquence = voice("Flo", .standard, .female, id: "com.apple.eloquence.en-US.Flo")
        XCTAssertNil(VoiceChoice.voice(from: [french, personal, novelty, eloquence], language: "en-US", saved: nil))
        XCTAssertEqual(VoiceChoice.voice(from: [french, personal, novelty, standardFemale], language: "en-US", saved: nil)?.id,
                       "sf")
    }

    // MARK: The owner's pick

    func testSavedPickWinsWhileItIsInstalled() {
        let installed = [premiumFemale, standardFemale, enhancedMale]
        XCTAssertEqual(VoiceChoice.voice(from: installed, language: "en-US", saved: "em")?.id, "em")
    }

    func testSavedPickThatIsGoneFallsBackToTheAutomaticChoice() {
        let installed = [premiumFemale, standardFemale]
        XCTAssertEqual(VoiceChoice.voice(from: installed, language: "en-US", saved: "deleted")?.id, "pf")
    }

    @MainActor
    func testVoicePickIsRememberedAndCanGoBackToAutomatic() {
        let suite = "VoiceChoiceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertNil(Preferences(defaults: defaults).replyVoice)

        Preferences(defaults: defaults).setReplyVoice("com.apple.voice.premium.en-US.Zoe")
        XCTAssertEqual(Preferences(defaults: defaults).replyVoice, "com.apple.voice.premium.en-US.Zoe")
        XCTAssertEqual(defaults.string(forKey: Preferences.Keys.replyVoice), "com.apple.voice.premium.en-US.Zoe")

        Preferences(defaults: defaults).setReplyVoice(nil)
        XCTAssertNil(Preferences(defaults: defaults).replyVoice)
        XCTAssertNil(defaults.string(forKey: Preferences.Keys.replyVoice))
    }

    // MARK: The picker and the hint

    func testGroupsAreEnglishOnlyBestQualityFirstAndByName() {
        let french = voice("Amelie", .premium, .female, language: "fr-FR")
        let groups = VoiceChoice.groups([standardFemale, enhancedMale, enhancedFemale, premiumFemale, french])
        XCTAssertEqual(groups.map(\.quality), [.premium, .enhanced, .standard])
        XCTAssertEqual(groups.map { $0.voices.map(\.name) }, [["Zoe"], ["Ava", "Tom"], ["Samantha"]])
    }

    func testDownloadHintOnlyWhenNoEnglishPremiumOrEnhancedVoice() {
        XCTAssertTrue(VoiceChoice.needsBetterVoice([standardFemale]))
        XCTAssertTrue(VoiceChoice.needsBetterVoice([standardFemale, voice("Amelie", .premium, .female, language: "fr-FR")]))
        XCTAssertTrue(VoiceChoice.needsBetterVoice([]))
        XCTAssertFalse(VoiceChoice.needsBetterVoice([standardFemale, enhancedMale]))
        XCTAssertTrue(VoiceChoice.downloadHint.contains("Voices"))
    }

    // MARK: Rate and pitch

    func testRateAndPitchStayAtTheSystemDefaults() {
        let utterance = UtteranceStyle.utterance("Done.", voice: nil)
        XCTAssertEqual(utterance.rate, AVSpeechUtteranceDefaultSpeechRate)
        XCTAssertEqual(utterance.pitchMultiplier, 1.0)
        XCTAssertEqual(utterance.rate, AVSpeechUtterance(string: "Done.").rate)
        XCTAssertEqual(utterance.pitchMultiplier, AVSpeechUtterance(string: "Done.").pitchMultiplier)
    }
}
