import Foundation
import AVFoundation
import Speech
import Combine

/// 原生端侧语音输入控制器（Speech + AVAudioEngine），零第三方接口。
@MainActor
final class VoiceInputController: ObservableObject {
    enum State: Equatable {
        case idle
        case requestingPermission
        case listening
        case error(String)

        var isListening: Bool {
            if case .listening = self { return true }
            return false
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var transcript: String = ""
    @Published private(set) var levels: [CGFloat] = [0.18, 0.25, 0.2, 0.28, 0.16]

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var sessionToken = UUID()

    func toggle(onComplete: @escaping (String) -> Void) {
        if state.isListening {
            finish(onComplete: onComplete)
        } else {
            Task { await start() }
        }
    }

    func start() async {
        cancel()
        let token = UUID()
        sessionToken = token
        state = .requestingPermission

        let speechAuthorized = await requestSpeechAuthorization()
        guard sessionToken == token else { return }
        guard speechAuthorized else {
            PIHaptics.warning()
            state = .error("请在系统设置中开启语音识别权限")
            return
        }

        let micAuthorized = await requestMicrophoneAuthorization()
        guard sessionToken == token else { return }
        guard micAuthorized else {
            PIHaptics.warning()
            state = .error("请在系统设置中开启麦克风权限")
            return
        }

        let recognizer = preferredRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            PIHaptics.warning()
            state = .error("当前设备暂不可用系统语音识别")
            return
        }

        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }

            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                state = .error("未检测到可用麦克风输入")
                return
            }

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, weak request] buffer, _ in
                request?.append(buffer)
                let rms = Self.computeNormalizedRMS(buffer: buffer)
                Task { @MainActor [weak self] in
                    guard let self, self.sessionToken == token, self.state.isListening else { return }
                    self.pushLevel(rms)
                }
            }

            engine.prepare()
            try engine.start()

            audioEngine = engine
            recognitionRequest = request
            transcript = ""
            state = .listening
            PIHaptics.light()

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionToken == token else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                    }
                    if let error, self.state.isListening {
                        let nsError = error as NSError
                        // 正常停止或取消不提示错误。
                        if nsError.code != 216 && nsError.code != 1110 {
                            self.stopAudioEngine()
                            self.state = .error("语音识别已中断")
                        }
                    }
                }
            }
        } catch {
            stopAudioEngine()
            PIHaptics.error()
            state = .error("无法启动录音：\(error.localizedDescription)")
        }
    }

    func finish(onComplete: @escaping (String) -> Void) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        stopAudioEngine()
        state = .idle
        transcript = ""
        levels = [0.18, 0.25, 0.2, 0.28, 0.16]
        if !text.isEmpty {
            PIHaptics.light()
            onComplete(text)
        }
    }

    func cancel() {
        sessionToken = UUID()
        stopAudioEngine()
        state = .idle
        transcript = ""
        levels = [0.18, 0.25, 0.2, 0.28, 0.16]
    }

    func dismissError() {
        if case .error = state { state = .idle }
    }

    private func stopAudioEngine() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func pushLevel(_ rms: CGFloat) {
        let clamped = max(0.16, min(1.0, rms))
        var next = levels
        if next.count >= 5 { next.removeFirst() }
        next.append(clamped)
        levels = next
    }

    private func preferredRecognizer() -> SFSpeechRecognizer? {
        if let current = SFSpeechRecognizer(locale: Locale.current), current.isAvailable {
            return current
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    private func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private func requestMicrophoneAuthorization() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }

    private nonisolated static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData?[0] else { return 0.18 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0.18 }
        var sum: Float = 0
        for i in stride(from: 0, to: count, by: 4) {
            let sample = channelData[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(max(1, count / 4)))
        let db = 20 * log10(max(rms, 0.0001))
        let normalized = (db + 50) / 45
        return CGFloat(max(0.16, min(1.0, normalized)))
    }
}
