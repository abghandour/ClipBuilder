import AppKit
import SwiftUI

/// Takes the keyboard away from whatever holds it inside the workspace pane.
/// The sidebar keeps it, so arrow keys still walk its rows.
final class WorkspacePaneFocus {
    fileprivate(set) weak var anchor: NSView?

    func release() {
        guard let anchor, let window = anchor.window,
              let responder = window.firstResponder as? NSView else { return }
        // A field being edited is represented by the window's shared editor,
        // which sits inside the field.
        if responder.isDescendant(of: Self.pane(holding: anchor)) {
            window.makeFirstResponder(nil)
        }
    }

    /// The split view pane around the view, or its topmost ancestor.
    static func pane(holding view: NSView) -> NSView {
        var pane = view
        while let parent = pane.superview, !(parent is NSSplitView) { pane = parent }
        return pane
    }
}

/// Marks the workspace pane in the AppKit hierarchy; draws nothing.
struct WorkspacePaneAnchor: NSViewRepresentable {
    let focus: WorkspacePaneFocus

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        focus.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { focus.anchor = view }
}
