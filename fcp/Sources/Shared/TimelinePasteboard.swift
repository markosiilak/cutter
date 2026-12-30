// Reads what Final Cut puts on the clipboard for Copy in the timeline. The
// format is private (a keyed archive inside a plist), so it may change between
// Final Cut versions. The archive is only walked as data: nothing is unarchived
// into objects.
import Foundation

let timelinePasteboardType = "com.apple.flexo.proFFPasteboardUTI"

private struct Archive {
    private let objects: [XMLElement]
    let top: XMLElement

    init(_ data: Data) throws {
        // Re-encode as XML so that object references become readable CF$UID dicts.
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        guard let root = try XMLDocument(data: xml).rootElement()?.children?.first as? XMLElement
        else { throw CutterError("Could not read the clipboard data.") }
        let dict = Archive.dictionary(root)
        guard let list = dict["$objects"], let top = dict["$top"]
        else { throw CutterError("Could not read the clipboard data.") }
        objects = list.children?.compactMap { $0 as? XMLElement } ?? []
        self.top = top
    }

    private static func dictionary(_ element: XMLElement) -> [String: XMLElement] {
        let children = element.children?.compactMap { $0 as? XMLElement } ?? []
        var result: [String: XMLElement] = [:]
        for i in stride(from: 0, to: children.count - 1, by: 2) {
            result[children[i].stringValue ?? ""] = children[i + 1]
        }
        return result
    }

    /// Follows a reference, if the element is one.
    func resolve(_ element: XMLElement?) -> XMLElement? {
        guard let element, element.name == "dict",
              let uid = Archive.dictionary(element)["CF$UID"], let i = Int(uid.stringValue ?? ""),
              objects.indices.contains(i)
        else { return element }
        return objects[i]
    }

    func field(_ element: XMLElement?, _ key: String) -> XMLElement? {
        guard let element = resolve(element), element.name == "dict" else { return nil }
        return resolve(Archive.dictionary(element)[key])
    }

    /// Items of an archived array or set.
    func items(_ element: XMLElement?) -> [XMLElement] {
        field(element, "NS.objects")?.children?.compactMap { resolve($0 as? XMLElement) } ?? []
    }

    /// Value for a key of an archived dictionary.
    func value(_ element: XMLElement?, _ key: String) -> XMLElement? {
        let names = field(element, "NS.keys")?.children?.compactMap { resolve($0 as? XMLElement)?.stringValue } ?? []
        let values = field(element, "NS.objects")?.children?.compactMap { $0 as? XMLElement } ?? []
        guard let i = names.firstIndex(of: key), i < values.count else { return nil }
        return resolve(values[i])
    }

    func string(_ element: XMLElement?) -> String? {
        let element = resolve(element)
        if element?.name == "string" { return element?.stringValue }
        return field(element, "NS.string")?.stringValue
    }
}

/// Parses "{(a/b),(c/d)}" into start and duration in seconds.
private func parseRange(_ text: String?) -> (start: Double, duration: Double)? {
    let numbers = (text ?? "").split(whereSeparator: { "{}(),/ ".contains($0) }).compactMap { Double($0) }
    guard numbers.count == 4, numbers[1] != 0, numbers[3] != 0 else { return nil }
    return (numbers[0] / numbers[1], numbers[2] / numbers[3])
}

func parseTimelinePasteboard(_ data: Data) throws -> DroppedClip {
    let outer = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    guard let inner = outer?["ffpasteboardobject"] as? Data else {
        throw CutterError("The clipboard does not contain a Final Cut clip.")
    }
    let archive = try Archive(inner)

    var assets: [String: XMLElement] = [:]
    for asset in archive.items(archive.field(archive.top, "media")) {
        if let id = archive.string(archive.field(asset, "mediaIdentifier")) { assets[id] = asset }
    }
    /// The media a timeline item shows, looking inside its components.
    func mediaID(_ item: XMLElement, depth: Int = 0) -> String? {
        if let id = archive.string(archive.field(archive.field(item, "media"), "mediaIdentifier")) { return id }
        guard depth < 4 else { return nil }
        return archive.items(archive.field(item, "containedItems")).lazy
            .compactMap { mediaID($0, depth: depth + 1) }.first
    }

    let root = archive.field(archive.top, "root")
    let containers = archive.items(archive.value(root, "objects"))
    // The copied items sit inside a wrapper called __timelineContainerClip.
    let clips = containers.flatMap { container -> [XMLElement] in
        archive.string(archive.field(container, "displayName")) == "__timelineContainerClip"
            ? archive.items(archive.field(container, "containedItems")) : [container]
    }

    var result: DroppedClip?
    var skipped = 0
    for clip in clips {
        guard let id = mediaID(clip), let asset = assets[id],
              let range = parseRange(archive.string(archive.field(clip, "clippedRange"))),
              let media = parseRange(archive.string(archive.field(asset, "mediaRange")))
        else { continue } // gaps, transitions, titles
        if let result, result.assetUID != id {
            skipped += 1
            continue
        }
        if result == nil {
            let rep = archive.field(asset, "originalMediaRep")
            let stored = archive.value(archive.value(archive.field(rep, "metadata"), "FFMediaRep"), "bookmark")
            guard let text = stored?.stringValue,
                  let bookmark = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
                  let path = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path
            else { throw CutterError("Could not find the clip's file location. Is the file missing?") }
            result = DroppedClip(url: URL(fileURLWithPath: path))
            result?.bookmark = bookmark
            result?.assetUID = id
            result?.name = archive.string(archive.field(clip, "displayName"))
        }
        let start = range.start - media.start
        guard start > -0.001, start + range.duration < media.duration + 0.05 else {
            throw CutterError("This clip's timeline is not supported (compound, synced, or retimed clip).")
        }
        result?.selections.append(TimeSpan(start: max(0, start), end: start + range.duration))
    }

    guard var result else { throw CutterError("The selection contains no video clips.") }
    if skipped > 0 { result.assetCount = 2 }
    return result
}
