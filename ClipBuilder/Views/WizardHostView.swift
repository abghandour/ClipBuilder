import SwiftUI

struct WizardHostView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store

        PageTabs(tabs: WizardMode.allCases, selection: $store.wizardMode, label: \.label,
                 fills: true, padding: 0) { mode in
            switch mode {
            case .neo:
                NeoWizardView()
                    .id(store.profileGeneration)
            case .full:
                WizardView()
            case .express:
                MiniWizardView(profileName: store.activeProfile.profileName)
                    .id(store.activeProfile.profileName)
            }
        }
        .padding(Theme.spaceS)
        .accessibilityLabel("Wizard mode")
        // Ask AI acts on Express's or Full's settings; Neo has none of its own yet.
        .modifier(WizardAskAI(isOn: store.wizardMode != .neo))
    }
}

private struct WizardAskAI: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.askAI(isOn ? WizardAssistant() : nil)
    }
}
