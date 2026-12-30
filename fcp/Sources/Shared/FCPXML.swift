// Reads the FCPXML Final Cut puts on the pasteboard and writes the cut project.
import Foundation

/// A media file (and optionally a selected part of it) dragged from Final Cut.
struct DroppedClip {
    var url: URL
    var bookmark: Data?
    var assetUID: String?
    var name: String?
    /// Selected parts in seconds from the start of the file; empty = all of it.
    var selections: [TimeSpan] = []
    var assetCount = 1
}

func parseTime(_ text: String?) -> Double? {
    guard var text, text.hasSuffix("s") else { return nil }
    text.removeLast()
    let parts = text.split(separator: "/")
    if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b != 0 { return a / b }
    return parts.count == 1 ? Double(parts[0]) : nil
}

func parseDroppedFCPXML(_ data: Data) throws -> DroppedClip {
    let document = try XMLDocument(data: data)
    let assets = try document.nodes(forXPath: "//resources/asset").compactMap { $0 as? XMLElement }
    func attr(_ element: XMLElement, _ name: String) -> String? {
        element.attribute(forName: name)?.stringValue
    }

    // Prefer the asset the first clip points to.
    let clips = try document.nodes(forXPath: "//asset-clip | //clip | //ref-clip | //mc-clip | //sync-clip")
        .compactMap { $0 as? XMLElement }
    let clip = clips.first
    var ref = clip.flatMap { attr($0, "ref") }
    if ref == nil, let clip {
        ref = try clip.nodes(forXPath: ".//video | .//audio").compactMap { ($0 as? XMLElement).flatMap { attr($0, "ref") } }.first
    }

    guard let asset = assets.first(where: { attr($0, "id") == ref }) ?? assets.first,
          let rep = asset.elements(forName: "media-rep").first(where: { attr($0, "kind") != "proxy-media" }),
          let src = attr(rep, "src"), let url = URL(string: src), url.isFileURL
    else {
        throw CutterError("Lohistatud klipist ei leidnud meediafaili. Lohista tavaline klipp, mitte projekt ega liitklipp.")
    }

    var dropped = DroppedClip(url: url)
    dropped.bookmark = rep.elements(forName: "bookmark").first?.stringValue
        .flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
    dropped.assetUID = attr(asset, "uid")
    dropped.name = clip.flatMap { attr($0, "name") } ?? attr(asset, "name")
    dropped.assetCount = assets.count

    if let clip, let duration = parseTime(attr(clip, "duration")) {
        let assetStart = parseTime(attr(asset, "start")) ?? 0
        let start = max(0, (parseTime(attr(clip, "start")) ?? assetStart) - assetStart)
        dropped.selections = [TimeSpan(start: start, end: start + duration)]
    }
    return dropped
}

/// Limits ranges to the selected parts of the file, in selection order.
func restrict(_ ranges: [TimeSpan], to selections: [TimeSpan]) -> [TimeSpan] {
    guard !selections.isEmpty else { return ranges }
    return selections.flatMap { selection in
        ranges.compactMap {
            let span = TimeSpan(start: max($0.start, selection.start), end: min($0.end, selection.end))
            return span.end - span.start > 0.001 ? span : nil
        }
    }
}

/// Final Cut's name for a video format. It rejects a sequence whose format it
/// cannot identify.
func formatName(width: Int, height: Int, rate: FrameRate) -> String {
    let codes = ["23.98": "2398", "24.00": "24", "25.00": "25", "29.97": "2997", "30.00": "30",
                 "50.00": "50", "59.94": "5994", "60.00": "60"]
    guard let code = codes[String(format: "%.2f", rate.fps)] else { return "FFVideoFormatRateUndefined" }
    switch (width, height) {
    case (1280, 720), (1920, 1080): return "FFVideoFormat\(height)p\(code)"
    case (3840, 2160), (4096, 2160): return "FFVideoFormat\(width)x\(height)p\(code)"
    default: return "FFVideoFormatRateUndefined"
    }
}

struct CutProject {
    var xml: Data
    var clipCount: Int
    var keptSeconds: Double
}

/// One project whose spine holds the kept ranges back to back, all referring to
/// the original media. Every time is a whole number of frames.
func makeFCPXML(media: MediaInfo, ranges: [TimeSpan], assetUID: String? = nil, bookmark: Data? = nil) throws -> CutProject {
    let rate = media.rate
    func time(_ frames: Int) -> String {
        frames == 0 ? "0s" : "\(frames * rate.num)/\(rate.den)s"
    }
    func element(_ name: String, _ attributes: [(String, String)], _ children: [XMLElement] = []) -> XMLElement {
        let node = XMLElement(name: name)
        for (key, value) in attributes {
            node.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode)
        }
        children.forEach { node.addChild($0) }
        return node
    }

    var clips: [XMLElement] = []
    var record = 0
    var previousEnd = 0
    var previousStart = 0.0
    for range in ranges {
        // Selections may go back in the file; only neighbours must not overlap.
        if range.start < previousStart { previousEnd = 0 }
        previousStart = range.start
        let start = max(previousEnd, Int((range.start * rate.fps).rounded()))
        let end = min(media.durationFrames, Int((range.end * rate.fps).rounded()))
        guard end > start else { continue }
        clips.append(element("asset-clip", [
            ("ref", "r2"), ("offset", time(record)), ("name", media.name),
            ("start", time(media.startFrame + start)), ("duration", time(end - start)),
            ("format", "r1"), ("tcFormat", media.dropFrame ? "DF" : "NDF"),
        ]))
        record += end - start
        previousEnd = end
    }
    if clips.isEmpty { throw CutterError("Valitud osas kõnet ei leitud. Proovi madalamat läve.") }

    let rep = element("media-rep", [("kind", "original-media"), ("src", media.url.absoluteString)])
    if let bookmark {
        rep.addChild(element("bookmark", []))
        rep.children?.last?.stringValue = bookmark.base64EncodedString()
    }
    var assetAttributes = [
        ("id", "r2"), ("name", media.name), ("start", time(media.startFrame)),
        ("duration", time(media.durationFrames)), ("hasVideo", "1"), ("format", "r1"),
        ("hasAudio", "1"), ("videoSources", "1"), ("audioSources", "1"),
        ("audioChannels", String(media.audioChannels)), ("audioRate", String(media.audioRate)),
    ]
    if let assetUID { assetAttributes.append(("uid", assetUID)) }

    let resources = element("resources", [], [
        element("format", [("id", "r1"), ("name", formatName(width: media.width, height: media.height, rate: rate)),
                           ("frameDuration", "\(rate.num)/\(rate.den)s"),
                           ("width", String(media.width)), ("height", String(media.height))]),
        element("asset", assetAttributes, [rep]),
    ])
    let sequence = element("sequence", [
        ("format", "r1"), ("duration", time(record)), ("tcStart", "0s"),
        ("tcFormat", media.dropFrame ? "DF" : "NDF"),
        ("audioLayout", media.audioChannels == 1 ? "mono" : "stereo"), ("audioRate", "48k"),
    ], [element("spine", [], clips)])
    let event = element("event", [("name", "Cutter")], [
        element("project", [("name", "\(media.name) (lõigatud)")], [sequence]),
    ])

    let document = XMLDocument(rootElement: element("fcpxml", [("version", "1.13")], [resources, event]))
    document.characterEncoding = "UTF-8"
    let dtd = XMLDTD()
    dtd.name = "fcpxml"
    document.dtd = dtd
    return CutProject(xml: document.xmlData(options: .nodePrettyPrint),
                      clipCount: clips.count,
                      keptSeconds: Double(record) / rate.fps)
}
