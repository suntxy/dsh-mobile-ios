import Foundation
import AVFoundation
import Speech

/// On-device microphone dictation for the composer. Uses Apple's Speech framework
/// (same idea as dsh's experimental voice input) so the phone can dictate a prompt
/// without reaching any extra server. Transcript text is editable in the normal draft.
@MainActor
final class SpeechInputController: ObservableObject {
    @Published var isRecording = false
    @Published var errorText: String?
    @Published var level: Float = 0
    var onTranscript: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// UI-test hook: don't touch the microphone; tap-to-dictate inserts a fixed draft.
    private var demoMode: Bool { ProcessInfo.processInfo.arguments.contains("-uitest-voice-demo") }

    func toggle() {
        if isRecording { stop() } else if demoMode { demoDictate() } else { Task { await start() } }
    }

    private func demoDictate() {
        errorText = nil
        onTranscript?("请检查当前项目状态并总结重点")
        isRecording = false
    }

    private func start() async {
        errorText = nil
        guard await requestPermissions() else {
            errorText = L10n.t("需要麦克风和语音识别权限才能使用语音输入")
            return
        }
        let language = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-CN" : "en-US"
        let rec = SFSpeechRecognizer(locale: Locale(identifier: language)) ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        guard let rec, rec.isAvailable else {
            errorText = L10n.t("当前设备暂不支持语音识别")
            return
        }
        recognizer = rec
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.taskHint = .dictation
            if rec.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
            request = req
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.request?.append(buffer)
                let power = buffer.floatChannelData?[0].pointee ?? 0
                Task { @MainActor [weak self] in self?.level = abs(power) }
            }
            engine.prepare()
            try engine.start()
            isRecording = true
            task = rec.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                        self.onTranscript?(text)
                    }
                    if let error {
                        let ns = error as NSError
                        // 1110 = no speech detected / 216 = cancelled: stop quietly.
                        if ns.code != 216, ns.code != 1110, self.isRecording {
                            self.errorText = L10n.f("语音识别失败：%@", "\(ns.localizedDescription)")
                        }
                        self.stop()
                    } else if result?.isFinal == true {
                        self.stop()
                    }
                }
            }
        } catch {
            errorText = L10n.f("语音输入无法启动：%@", "\(error.localizedDescription)")
            stop()
        }
    }

    func stop() {
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func requestPermissions() async -> Bool {
        let speechStatus = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
        }
        guard speechStatus == .authorized else { return false }
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
        }
    }
}
