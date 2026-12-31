import AVFoundation
import UIKit

/// The iPhone's microphone for programs in Linux: `arecord` and `rec` (Distros.swift) ask for it through
/// the terminal (OSC 777;mic) and read the sound from a file that grows; Claude Code's voice dictation
/// records with them. It runs only while the program that asked does: that one marks the file every
/// moment and deletes it when it ends.
final class Microphone {
    private static var running: [String: Microphone] = [:]        // (main thread)

    private let engine = AVAudioEngine()
    private let file: URL
    private let out: FileHandle
    private var timer: Timer?

    /// `ask`: "PATH;RATE;CHANNELS".
    static func start(_ ask: String, root: URL) {
        let p = ask.split(separator: ";").map(String.init)
        guard p.count == 3, p[0].range(of: "^/tmp/\\.pocket-mic-[0-9]+$", options: .regularExpression) != nil,
              let rate = Double(p[1]), (8000...48000).contains(rate), let channels = UInt32(p[2]), (1...2).contains(channels) else { return }
        let file = root.appendingPathComponent(String(p[0].dropFirst()))
        guard running[file.path] == nil, FileManager.default.fileExists(atPath: file.path) else { return }
        AVAudioApplication.requestRecordPermission { ok in
            DispatchQueue.main.async {
                guard ok else { return no(file, "The microphone is off for Pocket Distro: Settings > Apps > Pocket Distro > Microphone.") }
                guard UIApplication.shared.applicationState == .active else { return no(file, "Pocket Distro must be on the screen to record.") }
                guard FileManager.default.fileExists(atPath: file.path) else { return }   // (it has ended meanwhile)
                guard let m = Microphone(file, rate, channels) else { return no(file, "The microphone could not be started.") }
                running[file.path] = m
            }
        }
    }

    private static func no(_ file: URL, _ why: String) {
        try? Data((why + "\n").utf8).write(to: URL(fileURLWithPath: file.path + ".no"))
    }

    private init?(_ file: URL, _ rate: Double, _ channels: UInt32) {
        guard let h = try? FileHandle(forWritingTo: file) else { return nil }
        self.file = file; out = h
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try audio.setActive(true)
            let input = engine.inputNode, from = input.outputFormat(forBus: 0)
            guard from.sampleRate > 0, from.channelCount > 0,      // (no microphone: installing a tap would end the app)
                  let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: channels, interleaved: true),
                  let convert = AVAudioConverter(from: from, to: to) else { Microphone.rest(); return nil }
            input.installTap(onBus: 0, bufferSize: 2048, format: from, block: Microphone.tap(convert, to, h))
            engine.prepare()
            try engine.start()
        } catch {
            engine.inputNode.removeTap(onBus: 0); Microphone.rest(); return nil
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// (runs on the audio thread)
    private static func tap(_ convert: AVAudioConverter, _ to: AVAudioFormat, _ out: FileHandle) -> AVAudioNodeTapBlock {
        { b, _ in
            let room = AVAudioFrameCount(Double(b.frameLength) * to.sampleRate / b.format.sampleRate) + 64
            guard let o = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: room) else { return }
            var given = false
            convert.convert(to: o, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return b
            }
            guard o.frameLength > 0, let s = o.int16ChannelData?[0] else { return }
            try? out.write(contentsOf: Data(bytes: s, count: Int(o.frameLength) * Int(to.streamDescription.pointee.mBytesPerFrame)))
        }
    }

    /// Whether the program still listens: its file is there, and it marked it a moment ago.
    private func look() {
        let mark = (try? FileManager.default.attributesOfItem(atPath: file.path + ".on"))?[.modificationDate] as? Date
        let there = FileManager.default.fileExists(atPath: file.path)
        if there, let mark, abs(mark.timeIntervalSinceNow) < 4 { return }
        timer?.invalidate()
        engine.inputNode.removeTap(onBus: 0); engine.stop()
        try? out.close()
        for f in ["", ".on", ".no"] { try? FileManager.default.removeItem(atPath: file.path + f) }
        Microphone.running[file.path] = nil
        if Microphone.running.isEmpty { Microphone.rest() }
    }

    private static func rest() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
}
