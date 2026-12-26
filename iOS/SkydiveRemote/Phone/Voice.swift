import AVFoundation
import Speech
import SwiftUI

/// Turns speech into text on this iPhone. Sound never leaves it.
@MainActor @Observable final class Ear {
    private(set) var listening = false
    private(set) var words = ""
    /// 0 to 1, for the moving bars.
    private(set) var level = 0.0
    var problem: String?

    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var clock: Task<Void, Never>?
    private var done: ((String) -> Void)?
    private var changed = ContinuousClock.now

    /// Calls `done` with what was said, after a short silence or a tap.
    func start(_ done: @escaping (String) -> Void) async {
        guard !listening else { return }
        problem = nil
        words = ""
        guard await AVAudioApplication.requestRecordPermission(),
              await withCheckedContinuation({ next in SFSpeechRecognizer.requestAuthorization { next.resume(returning: $0 == .authorized) } }) else {
            problem = "Allow the microphone and speech recognition for Skydive Remote in iPhone Settings."
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            problem = "This iPhone can’t recognise speech by itself in your language. Type instead."
            return
        }
        let engine = AVAudioEngine(), request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CancellationError() }
            Self.tap(input, format, request) { [weak self] level in Task { @MainActor in self?.level = level } }
            engine.prepare()
            try engine.start()
        } catch {
            problem = "The microphone isn’t available right now."
            quiet()
            return
        }
        (self.engine, self.request, self.done) = (engine, request, done)
        changed = .now
        listening = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString, last = result?.isFinal ?? false, failed = error != nil
            Task { @MainActor in
                guard let self, self.listening else { return }
                if let text, text != self.words, !text.isEmpty { self.words = text; self.changed = .now }
                if last || failed { self.finish() }
            }
        }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                if .now - self.changed > (self.words.isEmpty ? .seconds(7) : .milliseconds(1500)) { return self.finish() }
            }
        }
    }

    // Runs on the audio thread, so it must not belong to the main actor.
    private nonisolated static func tap(_ input: AVAudioInputNode, _ format: AVAudioFormat, _ request: SFSpeechAudioBufferRecognitionRequest, _ level: @escaping @Sendable (Double) -> Void) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let sum = (0..<Int(buffer.frameLength)).reduce(Float(0)) { $0 + samples[$1] * samples[$1] }
            let loudness = 20 * log10(max(1e-6, sqrt(sum / Float(buffer.frameLength))))
            level(Double(min(1, max(0, (loudness + 50) / 40))))
        }
    }

    func finish() {
        guard listening else { return }
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines), done = done
        cancel()
        if !said.isEmpty { done?(said) }
    }
    func cancel() {
        clock?.cancel(); clock = nil
        listening = false
        done = nil
        task?.cancel(); task = nil
        quiet()
        level = 0
    }
    private func quiet() {
        request?.endAudio(); request = nil
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Reads an answer aloud, when the question was spoken.
@MainActor final class Mouth {
    private let voice = AVSpeechSynthesizer()
    func say(_ text: String) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        voice.speak(AVSpeechUtterance(string: text))
    }
    func hush() { voice.stopSpeaking(at: .immediate) }
}
