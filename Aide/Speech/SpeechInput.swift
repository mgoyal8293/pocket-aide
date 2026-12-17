import AVFoundation
import Foundation
import Observation
import Speech

/// Listens through the microphone and turns the owner's English into text on the phone.
///
/// Uses the Speech framework with `requiresOnDeviceRecognition`, so audio never leaves the phone.
/// When the phone has no on-device model for the chosen English, it does not listen and says so.
/// Listening ends on a second tap, or after about two seconds of silence once words were heard.
/// It only hands over the words; what is done with them (typed into the box) is the screen's.
@MainActor
@Observable
final class SpeechInput {
    private(set) var isListening = false
    /// One line saying why listening could not start, shown under the message box.
    private(set) var problem: String?

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var silenceTimer: Task<Void, Never>?
    @ObservationIgnored private var heard = ""
    @ObservationIgnored private var onHeard: ((SpeechReport) -> Void)?
    @ObservationIgnored private var onFinished: ((String) -> Void)?
    @ObservationIgnored private var starting = false

    /// The English the phone listens in, and the voice that speaks replies.
    static func currentLocale() -> String {
        SpeechLocale.choose(
            current: Locale.current,
            preferredLanguages: Locale.preferredLanguages,
            supported: Set(SFSpeechRecognizer.supportedLocales().map(\.identifier))
        )
    }

    func clearProblem() {
        problem = nil
    }

    /// Asks for the microphone and speech recognition the first time, then listens.
    /// `onHeard` gets each result as it arrives (`SpeechReport`); `onFinished` gets the whole
    /// transcript once, when it stops.
    func start(onHeard: @escaping (SpeechReport) -> Void, onFinished: @escaping (String) -> Void) async {
        guard !isListening, !starting else { return }
        starting = true
        defer { starting = false }
        problem = nil

        let speech = await Self.speechPermission()
        if let line = SpeechProblemText.speechRecognition(speech) {
            problem = line
            return
        }
        let microphone = await Self.microphonePermission()
        if let line = SpeechProblemText.microphone(microphone) {
            problem = line
            return
        }

        let locale = Self.currentLocale()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)), recognizer.isAvailable else {
            problem = SpeechProblemText.unavailable
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {
            problem = SpeechProblemText.noOnDevice(locale)
            return
        }

        self.onHeard = onHeard
        self.onFinished = onFinished
        heard = ""
        do {
            try begin(with: recognizer)
            isListening = true
            restartSilenceTimer(after: ListeningTiming.waitForFirstWord)
        } catch {
            tearDown()
            problem = SpeechProblemText.failed(error.localizedDescription)
        }
    }

    /// The owner tapped the mic again: stop and hand over what was heard.
    func stop() {
        finish()
    }

    private func begin(with recognizer: SFSpeechRecognizer) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        self.request = request

        Self.installTap(on: audioEngine.inputNode, feeding: request)
        audioEngine.prepare()
        try audioEngine.start()

        task = Self.recognitionTask(recognizer, request: request) { [weak self] report, isFinal, failure in
            Task { @MainActor in
                self?.handle(report, isFinal: isFinal, failure: failure)
            }
        }
    }

    private func handle(_ report: SpeechReport?, isFinal: Bool, failure: String?) {
        guard isListening else { return }
        if let report, !report.text.isEmpty {
            heard = report.text
            onHeard?(report)
            restartSilenceTimer(after: ListeningTiming.silenceAfterSpeech)
        }
        if isFinal {
            finish()
        } else if let failure {
            let hadWords = !heard.isEmpty
            finish()
            if !hadWords {
                problem = SpeechProblemText.failed(failure)
            }
        }
    }

    private func restartSilenceTimer(after delay: Duration) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    private func finish() {
        guard isListening else { return }
        isListening = false
        let transcript = heard
        let finished = onFinished
        tearDown()
        finished?(transcript)
    }

    private func tearDown() {
        silenceTimer?.cancel()
        silenceTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        onHeard = nil
        onFinished = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // The audio tap and the recognizer call back on their own threads, so their closures are made
    // outside the main actor.

    nonisolated private static func installTap(on input: AVAudioInputNode, feeding request: SFSpeechAudioBufferRecognitionRequest) {
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated private static func recognitionTask(
        _ recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        handler: @escaping @Sendable (SpeechReport?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            // When it arrived, as well as the recognizer's own first-word time: that one is not
            // accurate until a result is final, and going by it typed one line twice.
            let report = result.map {
                SpeechReport(text: $0.bestTranscription.formattedString,
                             firstWordTime: $0.bestTranscription.segments.first?.timestamp,
                             arrived: ProcessInfo.processInfo.systemUptime)
            }
            let isFinal = result?.isFinal ?? false
            var failure: String?
            if let error = error as NSError?, !isFinal, !Self.isQuietEnd(error) {
                failure = error.localizedDescription
            }
            handler(report, isFinal || (error != nil && failure == nil), failure)
        }
    }

    /// Errors that only mean listening ended (cancelled, or nothing was said).
    nonisolated private static func isQuietEnd(_ error: NSError) -> Bool {
        // 216 and 301: the request was cancelled. 1110: no speech was detected.
        [216, 301, 1110].contains(error.code)
    }

    nonisolated private static func speechPermission() async -> SpeechPermission {
        let status: SFSpeechRecognizerAuthorizationStatus
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        } else {
            status = SFSpeechRecognizer.authorizationStatus()
        }
        switch status {
        case .authorized: return .granted
        case .restricted: return .restricted
        default: return .denied
        }
    }

    nonisolated private static func microphonePermission() async -> SpeechPermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return .granted
        case .denied:
            return .denied
        default:
            return await AVAudioApplication.requestRecordPermission() ? .granted : .denied
        }
    }
}
