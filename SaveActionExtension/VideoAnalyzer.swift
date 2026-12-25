import Foundation
import AVFoundation
import Vision
import Speech

/// Turns a shared *video* into one text blob for the title extractor, entirely
/// on-device: it OCRs a handful of sampled frames (on-screen text — titles,
/// captions, rankings baked into the video) and transcribes the narration
/// (spoken audio). Foundation Models is text-only, so this is how we let it
/// "read" a video.
///
/// Both halves are best-effort and run concurrently — either can return empty
/// (no audio track, speech unavailable, unreadable frames) without failing the
/// whole analysis.
struct VideoAnalyzer {

    /// `@concurrent` keeps all of this off the caller's actor: with
    /// nonisolated(nonsending) as the default, a plain async method would run
    /// the synchronous Vision/AVFoundation work on the MAIN actor when called
    /// from the share UI's model — freezing the sheet.
    /// Narration transcription is skippable: for videos downloaded from a
    /// link's metadata it's the slowest step and on-screen text is the signal.
    @concurrent func analyze(url: URL, transcribeNarration: Bool = true) async -> String {
        async let framesText = extractFrameText(from: url)

        var pieces: [String] = []
        if transcribeNarration {
            async let spokenText = transcribeAudio(from: url)
            let frames = await framesText
            if !frames.isEmpty { pieces.append(frames) }
            let spoken = await spokenText
            if !spoken.isEmpty { pieces.append("Narration: " + spoken) }
        } else {
            let frames = await framesText
            if !frames.isEmpty { pieces.append(frames) }
        }
        return pieces.joined(separator: "\n")
    }

    /// A few frames spread across the clip, for visual identification when the
    /// text passes come up empty. Spread beats count: one clear close-up
    /// mid-clip identifies a show better than ten frames of the same scene.
    @concurrent func representativeFrames(from url: URL, maxCount: Int = 3) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.maximumSize = CGSize(width: 1280, height: 1280)

        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return [] }

        let fractions: [Double] = [0.5, 0.25, 0.75, 0.1, 0.9]
        var frames: [CGImage] = []
        for fraction in fractions.prefix(max(1, maxCount)) {
            let time = CMTime(seconds: seconds * fraction, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                frames.append(image)
            }
        }
        return frames
    }

    // MARK: - Frame OCR

    @concurrent private func extractFrameText(from url: URL) async -> String {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        // OCR doesn't need full resolution; downscale for speed and memory.
        generator.maximumSize = CGSize(width: 1280, height: 1280)

        let times = await sampleTimes(for: asset)
        guard !times.isEmpty else { return "" }

        // Dedupe lines across frames — a title card shows the same text for many
        // frames, and we don't want to flood the model with repeats.
        var seen = Set<String>()
        var lines: [String] = []
        for time in times {
            guard let cgImage = try? await generator.image(at: time).image else { continue }
            guard let text = await Self.recognizeText(in: cgImage) else { continue }
            for raw in text.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard line.count >= 2, seen.insert(line.lowercased()).inserted else { continue }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Up to ~12 evenly spaced timestamps across the clip.
    private nonisolated func sampleTimes(for asset: AVURLAsset) async -> [CMTime] {
        let zero = CMTime(seconds: 0, preferredTimescale: 600)
        guard let duration = try? await asset.load(.duration) else { return [zero] }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return [zero] }

        let maxFrames = 12
        let step = max(1.5, seconds / Double(maxFrames))
        var times: [CMTime] = []
        var t = 0.0
        while t < seconds && times.count < maxFrames {
            times.append(CMTime(seconds: t, preferredTimescale: 600))
            t += step
        }
        return times.isEmpty ? [zero] : times
    }

    /// On-device Vision text recognition for a single frame. `@concurrent`
    /// forces it onto the cooperative pool — nonisolated(nonsending) is the
    /// target default, so without it the synchronous (CPU-heavy) `perform`
    /// would run on whatever actor called it, including the main one.
    @concurrent static func recognizeText(in cgImage: CGImage) async -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        let lines = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Audio transcription

    private nonisolated func transcribeAudio(from url: URL) async -> String {
        // Skip entirely if the clip has no audio track.
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              !tracks.isEmpty else { return "" }

        guard await Self.requestSpeechAuthorization(),
              let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { return "" }

        let request = SFSpeechURLRecognitionRequest(url: url)
        // Keep it private: force on-device recognition. If the device/locale can't,
        // the task errors and we fall back to frames-only.
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            let oneShot = OneShotString(continuation)
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    oneShot.resume(result.bestTranscription.formattedString)
                } else if error != nil {
                    oneShot.resume("")
                }
            }
            // Watchdog: speech recognition can stall without ever delivering a
            // final result or an error — never leave the share sheet hanging.
            Task {
                try? await Task.sleep(for: .seconds(30))
                oneShot.resume("")
            }
        }
    }

    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
}

/// One-shot guard so a recognition callback (which can fire on an arbitrary
/// queue) resumes its continuation exactly once.
private final class OneShotString: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private let continuation: CheckedContinuation<String, Never>

    init(_ continuation: CheckedContinuation<String, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        guard !resumed else { return }
        resumed = true
        continuation.resume(returning: value)
    }
}
