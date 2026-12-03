import CryptoKit
import Foundation

/// The overlay text of a drawn pause (`Telestration.caption`) as text
/// overlays of a timeline: a kicker over one line, on screen for exactly as
/// long as the picture pauses. Derived from the hold clips at render time,
/// so it is never stored twice and follows the drawing when it is edited.
///
/// The drawing itself is on the source pixels, under the crop; this text is
/// in output space, over it.
nonisolated enum TelestrationCaptions {
    /// Vertical centre of the text, as a share of the frame height: the
    /// lower third, above where the platforms put their own text.
    static let centerY = 0.74
    static let accent = "#FFD60A"
    /// Two pieces of one pause closer than this are the same pause.
    static let joinTolerance = 0.01

    static func overlays(in document: TimelineDocument) -> [TextOverlayItem] {
        var items: [TextOverlayItem] = []
        var lastCaption: Telestration.Caption?
        for clip in document.videoTrack.sorted(by: { $0.startTime < $1.startTime }) {
            guard clip.hold == true, let caption = clip.telestration?.caption,
                  let item = overlay(caption, start: clip.startTime, end: clip.startTime + clip.duration) else {
                lastCaption = nil
                continue
            }
            // A pause split in two by a window or a transition shows its text once.
            if caption == lastCaption, let last = items.indices.last,
               abs(items[last].endTime - item.startTime) <= joinTolerance {
                items[last].endTime = item.endTime
            } else {
                items.append(item)
            }
            lastCaption = caption
        }
        return items
    }

    static func overlay(_ caption: Telestration.Caption, start: Double, end: Double) -> TextOverlayItem? {
        let kicker = Telestration.spoken(caption.kicker), line = Telestration.spoken(caption.line)
        guard end > start, kicker != nil || line != nil else { return nil }
        var item = TextOverlayItem()
        // The same pause is the same overlay on every render, so a cached segment still matches.
        item.uid = identity("\(kicker ?? "")|\(line ?? "")|\(start)|\(end)")
        item.design = "hero"
        // The hero needs a headline: a kicker alone is the headline.
        item.text = line ?? kicker ?? ""
        item.kicker = line == nil ? nil : kicker?.uppercased()
        item.accentColor = accent
        item.fontfamily = "Anton"
        item.fontsize = 54
        item.strokeColor = "black"
        item.strokeWidthEm = 0.05
        item.boxOpacity = 0
        item.wordsPerLine = 0 // Wrap at the width only: one short line stays one line.
        item.xFrac = 0.5
        item.yFrac = centerY
        item.wFrac = 0.86
        item.hFrac = 0.1
        item.startTime = start
        item.endTime = end
        item.transIn = "fade"
        item.transOut = "fade"
        return item
    }

    private static func identity(_ text: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }
}
