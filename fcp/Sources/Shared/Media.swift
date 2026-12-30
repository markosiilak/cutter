// Reads the properties Final Cut needs to reference a media file.
import AVFoundation

struct FrameRate {
    /// One frame lasts `num/den` seconds.
    let num: Int
    let den: Int
    var fps: Double { Double(den) / Double(num) }
}

struct MediaInfo {
    var url: URL
    var name: String
    var rate: FrameRate
    var width: Int
    var height: Int
    var durationFrames: Int
    var startFrame: Int      // source timecode of the first frame
    var dropFrame: Bool
    var audioChannels: Int
    var audioRate: Int
    var colorSpace: String   // as FCPXML writes it

    var duration: Double { Double(durationFrames) / rate.fps }
}

func frameRate(for fps: Double) -> FrameRate {
    for base in [24, 30, 48, 60, 120] {
        if abs(fps - Double(base) * 1000 / 1001) < 0.005 { return FrameRate(num: 1001, den: base * 1000) }
    }
    if abs(fps - fps.rounded()) < 0.01 { return FrameRate(num: 100, den: Int(fps.rounded()) * 100) }
    return FrameRate(num: 1000, den: Int((fps * 1000).rounded()))
}

func loadMedia(url: URL) async throws -> MediaInfo {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let video = try await asset.loadTracks(withMediaType: .video).first else {
        throw CutterError("No video track in file: \(url.lastPathComponent)")
    }
    let (fps, size, transform, timeRange) = try await video.load(
        .nominalFrameRate, .naturalSize, .preferredTransform, .timeRange)
    guard fps > 0 else { throw CutterError("Could not determine the frame rate.") }
    let rate = frameRate(for: Double(fps))
    let oriented = size.applying(transform)

    var channels = 2
    var audioRate = 48_000
    if let audio = try await asset.loadTracks(withMediaType: .audio).first,
       let format = try await audio.load(.formatDescriptions).first,
       let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
        channels = Int(basic.mChannelsPerFrame)
        audioRate = Int(basic.mSampleRate)
    }

    let transfer = try await video.load(.formatDescriptions).first
        .flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) }
        .map { String(describing: $0) }
    let hlg = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
    let pq = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
    let colorSpace = transfer == hlg ? "9-18-9 (Rec. 2020 HLG)"
        : transfer == pq ? "9-16-9 (Rec. 2020 PQ)" : "1-1-1 (Rec. 709)"

    let timecode = try await readTimecode(asset: asset)

    return MediaInfo(
        url: url,
        name: url.deletingPathExtension().lastPathComponent,
        rate: rate,
        width: Int(abs(oriented.width).rounded()),
        height: Int(abs(oriented.height).rounded()),
        durationFrames: Int((timeRange.duration.seconds * rate.fps).rounded()),
        startFrame: Int((timecode.seconds * rate.fps).rounded()),
        dropFrame: timecode.drop,
        audioChannels: channels,
        audioRate: audioRate,
        colorSpace: colorSpace)
}

/// Camera files often start at a non-zero timecode; Final Cut addresses the
/// media by it, so edits must be offset by the same amount.
private func readTimecode(asset: AVAsset) async throws -> (seconds: Double, drop: Bool) {
    guard let track = try await asset.loadTracks(withMediaType: .timecode).first,
          let format = try await track.load(.formatDescriptions).first
    else { return (0, false) }

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    guard reader.startReading() else { return (0, false) }
    defer { reader.cancelReading() }

    let type = CMFormatDescriptionGetMediaSubType(format)
    let drop = CMTimeCodeFormatDescriptionGetTimeCodeFlags(format) & kCMTimeCodeFlag_DropFrame != 0
    while let buffer = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
        var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        let size = type == kCMTimeCodeFormatType_TimeCode64 ? 8 : 4
        guard bytes.count >= size,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == kCMBlockBufferNoErr
        else { continue }
        // Big-endian frame number.
        let frame = bytes[0..<size].reduce(0) { $0 << 8 | Int($1) }
        // The timecode track counts at its own rate, which need not be the
        // video's (59.94 fps cameras often count at 29.97).
        let tick = CMTimeCodeFormatDescriptionGetFrameDuration(format).seconds
        return (Double(frame) * tick, drop)
    }
    return (0, false)
}
