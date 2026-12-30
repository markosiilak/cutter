// Command-line harness for the shared code: tests <video> [out.fcpxml]
import AVFoundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let media = try await loadMedia(url: url)
let levels = try await windowLevels(asset: AVURLAsset(url: url), windowMs: 20)
let ranges = speechRanges(levels: levels, duration: media.duration, settings: Settings())
let project = try makeFCPXML(media: media, ranges: ranges)
if CommandLine.arguments.count > 2 {
    try project.xml.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
print(ranges.map { String(format: "[%.3f,%.3f]", $0.start, $0.end) }.joined(separator: ","))
print("clips=\(project.clipCount) kept=\(project.keptSeconds) start=\(media.startFrame) fps=\(media.rate.fps)")

// Round trip through the drop parser, with a selection.
let dropped = try parseDroppedFCPXML(project.xml)
precondition(dropped.url == url.absoluteURL || dropped.url.path == url.path)
precondition(restrict(ranges, to: [TimeSpan(start: 1, end: 2)]).allSatisfy { $0.start >= 1 && $0.end <= 2 })
