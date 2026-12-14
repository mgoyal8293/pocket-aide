import AVFoundation
import Combine
import SwiftUI

/// The voice that reads replies: Automatic (the best installed English voice, female first), or
/// any installed English voice, grouped by quality, each with a sample to listen to. The choice is
/// remembered. The list refreshes when a voice is downloaded in Settings and Friday comes back.
struct VoicePicker: View {
    let preferences: Preferences
    let onDone: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var voices: [VoiceOption] = []
    @State private var speaker = ReplySpeaker()
    /// The listening English, read when the picker opens.
    @State private var language = SpeechLocale.fallback

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        speaker.playSample(current?.id, language: language)
                    } label: {
                        Label("Play sample", systemImage: "play.circle.fill")
                    }
                    .accessibilityHint("Plays the voice Friday will use")
                } footer: {
                    Text("If you hear nothing, check the Ring/Silent switch.")
                }

                if VoiceChoice.needsBetterVoice(voices) {
                    Section {
                        Text(VoiceChoice.downloadHint)
                            .font(.footnote)
                            .foregroundStyle(Theme.textPrimary)
                    }
                }

                Section {
                    row(title: "Automatic",
                        detail: automatic.map { "\($0.name), \(Self.qualityAndGender($0))" } ?? "The iPhone's own voice",
                        selected: preferences.replyVoice == nil || saved == nil,
                        sampleID: automatic?.id) {
                        preferences.setReplyVoice(nil)
                    }
                } footer: {
                    Text("The best English voice on this iPhone, a female voice first.")
                }

                ForEach(VoiceChoice.groups(voices)) { group in
                    Section(group.quality.title) {
                        ForEach(group.voices) { voice in
                            row(title: voice.name,
                                detail: [Self.languageName(voice.language), voice.genderLabel]
                                    .compactMap { $0 }.joined(separator: ", "),
                                selected: saved?.id == voice.id,
                                sampleID: voice.id) {
                                preferences.setReplyVoice(voice.id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Voice")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        speaker.stop()
                        onDone()
                    }
                }
            }
        }
        .tint(Theme.accent)
        .onAppear(perform: refresh)
        .onDisappear { speaker.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in
            refresh()
        }
    }

    /// The voice the owner picked, while it is still installed.
    private var saved: VoiceOption? {
        guard let id = preferences.replyVoice else { return nil }
        return voices.first { $0.id == id && $0.isEnglish && !$0.isPersonal }
    }

    private var automatic: VoiceOption? {
        VoiceChoice.automatic(from: voices, language: language)
    }

    /// The voice replies are read in now.
    private var current: VoiceOption? {
        VoiceChoice.voice(from: voices, language: language, saved: preferences.replyVoice)
    }

    private func refresh() {
        language = SpeechInput.currentLocale()
        voices = VoiceOption.installed()
    }

    private func row(title: String, detail: String, selected: Bool, sampleID: String?,
                     choose: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button(action: choose) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .foregroundStyle(Theme.textPrimary)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                speaker.playSample(sampleID, language: language)
            } label: {
                Image(systemName: "play.circle")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Play sample of \(title)")
        }
    }

    private static func qualityAndGender(_ voice: VoiceOption) -> String {
        [voice.quality.title, voice.genderLabel].compactMap { $0 }.joined(separator: ", ")
    }

    private static func languageName(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }
}
