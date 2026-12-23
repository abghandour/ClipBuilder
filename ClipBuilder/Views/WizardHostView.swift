import SwiftUI

struct WizardHostView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store

        PageTabs(tabs: WizardMode.allCases, selection: $store.wizardMode, label: \.label,
                 fills: true, padding: 0, help: \.summary,
                 // Nano's steps sit in the tab row (docs/Nano-Steps-Plan.md).
                 accessory: store.wizardMode == .nano ? AnyView(NanoStepBar())
                     : AnyView(Text(store.wizardMode.summary).font(.caption).foregroundStyle(.secondary)
                         .lineLimit(1).truncationMode(.tail).help(store.wizardMode.summary))) { mode in
            switch mode {
            case .nano:
                NanoWizardView()
                    .id(store.profileGeneration)
            case .full:
                WizardView()
            case .express:
                MiniWizardView(profileName: store.activeProfile.profileName)
                    .id(store.activeProfile.profileName)
            }
        }
        .padding(Theme.spaceS)
        // A container: without this the label replaces the name of Continue and Back.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Wizard mode")
        // Ask AI acts on Express's or Full's settings; Nano has none of its own yet.
        .modifier(WizardAskAI(isOn: store.wizardMode != .nano))
    }
}

private struct WizardAskAI: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.askAI(isOn ? WizardAssistant() : nil)
    }
}
