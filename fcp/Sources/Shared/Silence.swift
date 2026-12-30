// Speech detection. Mirrors src/audio.rs and src/segments.rs of the CLI.
import AVFoundation

struct Settings {
    var thresholdDB = -35.0
    var paddingMs = 200.0
    var minSilenceMs = 300.0
    var windowMs = 20.0
}

struct TimeSpan: Equatable {
    var start: Double
    var end: Double
}

struct CutterError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private let sampleRate = 16_000

/// Root-mean-square level (dBFS) of each window of the first audio track.
func windowLevels(asset: AVAsset, windowMs: Double) async throws -> [Double] {
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
        throw CutterError("The clip has no audio track.")
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? CutterError("Could not read the audio.")
    }

    let windowSamples = max(1, Int(Double(sampleRate) * windowMs / 1000))
    var levels: [Double] = []
    var sum = 0.0
    var filled = 0
    func flush() {
        let rms = (sum / Double(filled)).squareRoot()
        levels.append(20 * log10(max(rms, 1e-9)))
        sum = 0
        filled = 0
    }

    while let buffer = output.copyNextSampleBuffer() {
        try Task.checkCancellation()
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
        var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { throw CutterError("Could not read the audio.") }
        for sample in data {
            let value = Double(min(max(sample, -1), 1))
            sum += value * value
            filled += 1
            if filled == windowSamples { flush() }
        }
    }
    if reader.status == .failed {
        throw reader.error ?? CutterError("Audio reading was interrupted.")
    }
    if filled > 0 { flush() }
    if levels.isEmpty { throw CutterError("The audio track is empty.") }
    return levels
}

/// Sorted speech ranges in seconds. Empty when nothing is above the threshold.
func speechRanges(levels: [Double], duration: Double, settings: Settings) -> [TimeSpan] {
    let windowSec = Double(Int(Double(sampleRate) * settings.windowMs / 1000)) / Double(sampleRate)
    let pad = Int((settings.paddingMs / settings.windowMs).rounded())

    var mask = [Bool](repeating: false, count: levels.count)
    for (i, level) in levels.enumerated() where level > settings.thresholdDB {
        for j in max(0, i - pad)..<min(levels.count, i + pad + 1) { mask[j] = true }
    }

    var ranges: [TimeSpan] = []
    var start: Int?
    for i in 0...mask.count {
        let speech = i < mask.count && mask[i]
        if speech, start == nil { start = i }
        if !speech, let s = start {
            let span = TimeSpan(start: Double(s) * windowSec, end: Double(i) * windowSec)
            if let last = ranges.last, span.start - last.end < settings.minSilenceMs / 1000 {
                ranges[ranges.count - 1].end = span.end
            } else {
                ranges.append(span)
            }
            start = nil
        }
    }

    return ranges
        .map { TimeSpan(start: min($0.start, duration), end: min($0.end, duration)) }
        .filter { $0.end - $0.start > 0.001 }
}
