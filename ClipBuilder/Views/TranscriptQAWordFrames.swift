import SwiftUI

/// Word bounds in a transcript viewport's named coordinate space, kept by the
/// lines themselves: each line stores its words' placement as the layout
/// reports it and its origin as it scrolls; the panel reads the union of the
/// lines on screen. A direct store rather than a preference: a line the lazy
/// stack brings back can be drawn with its layout untouched, so nothing
/// re-emits its frames and the line cannot be clicked until something re-lays
/// it out (Express Transcript, 2026-11-04). Here a line's placement outlives
/// its view. What is on screen, and where, belongs to the view: removing or
/// moving a Nano passage gives the lines that stay other numbers, and SwiftUI
/// reports neither an appearance nor a new origin for those.
@MainActor @Observable
final class TranscriptQAWordFrames {
    /// Every on-screen line's word frames in the viewport space.
    private(set) var frames: [Int: CGRect] = [:]
    /// Word frames local to each line's layout, kept while the line is off screen.
    @ObservationIgnored private var placements: [Int: [Int: CGRect]] = [:]
    /// Where each line view is.
    @ObservationIgnored private var origins: [UUID: CGPoint] = [:]
    /// The line each view on screen draws.
    @ObservationIgnored private var shown: [UUID: Int] = [:]
    /// Placement arrives during layout, where the observed `frames` must not
    /// change; one flush per turn publishes them all.
    @ObservationIgnored private var flushScheduled = false

    /// Safe to call during layout: the frames change on the next turn.
    func place(line: Int, frames newPlacement: [Int: CGRect]) {
        guard placements[line] != newPlacement else { return }
        placements[line] = newPlacement
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { self.flush() }
    }

    /// Publish the placements reported since the last flush.
    func flush() {
        flushScheduled = false
        rebuild()
    }

    func move(view: UUID, to origin: CGPoint) {
        guard origins[view] != origin else { return }
        origins[view] = origin
        // Scrolling: the same words, elsewhere.
        if let line = shown[view] { frames.merge(offset(line, by: origin), uniquingKeysWith: { _, new in new }) }
    }

    func appear(line: Int, view: UUID) {
        guard shown[view] != line else { return }
        shown[view] = line
        rebuild()
    }

    /// The view draws a line of another number now. Off screen it has
    /// nothing to say: it appears under its new number.
    func renumber(view: UUID, line: Int) {
        if shown[view] != nil { appear(line: line, view: view) }
    }

    func disappear(view: UUID) {
        guard shown.removeValue(forKey: view) != nil else { return }
        rebuild()
    }

    /// After the transcript changes: words that no longer exist leave at once;
    /// the rest keep their measurements until the layout reports again, so an
    /// unchanged line (which SwiftUI need not lay out again) stays clickable.
    func keep(wordIDs: Set<Int>) {
        placements = placements.mapValues { $0.filter { wordIDs.contains($0.key) } }
        frames = frames.filter { wordIDs.contains($0.key) }
    }

    private func offset(_ line: Int, by origin: CGPoint) -> [Int: CGRect] {
        placements[line].map { TranscriptQATrim.offsetFrames($0, by: origin) } ?? [:]
    }

    /// From every line on screen at once: renumbered lines share word
    /// numbers for a moment, so one line's old words must not be taken out
    /// after another has published them as its own.
    private func rebuild() {
        var all: [Int: CGRect] = [:]
        for (view, line) in shown {
            guard let origin = origins[view] else { continue }
            all.merge(offset(line, by: origin), uniquingKeysWith: { _, new in new })
        }
        if all != frames { frames = all }
    }
}
