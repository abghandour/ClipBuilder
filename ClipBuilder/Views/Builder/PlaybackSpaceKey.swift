import SwiftUI

/// Space plays and stops, whatever a click or the page's opening left
/// focused: with macOS keyboard navigation on, a tab or button holds focus
/// and would swallow the key. Text fields keep it, and so does a control
/// reached with Tab, until the next click.
struct PlaybackSpaceKey: NSViewRepresentable {
    let isActive: Bool
    let toggle: () -> Void

    final class Coordinator {
        var monitor: Any?
        var owner: PlaybackSpaceKey
        var tabbed = false
        init(owner: PlaybackSpaceKey) { self.owner = owner }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak view, weak coordinator] event in
            let handled = MainActor.assumeIsolated {
                guard let coordinator, let window = view?.window, event.window === window else { return false }
                guard event.type == .keyDown else { coordinator.tabbed = false; return false }
                // Tab on another page, or ⌃Tab, moves no focus here.
                if event.keyCode == 48, coordinator.owner.isActive, window.attachedSheet == nil,
                   event.modifierFlags.intersection([.command, .control, .option]).isEmpty { coordinator.tabbed = true }
                guard coordinator.owner.isActive, event.keyCode == 49, !coordinator.tabbed, window.isKeyWindow, window.attachedSheet == nil,
                      !(window.firstResponder is NSText), !(window.firstResponder is NSTextField),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
                // A held key toggles once.
                if !event.isARepeat { coordinator.owner.toggle() }
                return true
            }
            return handled ? nil : event
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if isActive, !context.coordinator.owner.isActive { context.coordinator.tabbed = false }
        context.coordinator.owner = self
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }
}
