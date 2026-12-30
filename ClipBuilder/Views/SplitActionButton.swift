import SwiftUI

/// Two buttons in one accent shape: the main part runs `action`, the
/// narrow part on the right opens `menu`. Sources' Analyze shows a count
/// there (`AnalyzeStepsButton`); Generate shows a chevron and lists the
/// languages. Text is one line and never wraps; `fullWidth` stretches the
/// main part to fill its row (Nano).
struct SplitActionButton<MenuContent: View, MenuLabel: View>: View {
    var title: String
    var icon: String?
    var controlSize: ControlSize
    var fullWidth: Bool
    var help: String?
    var menuHelp: String?
    var menuAccessibilityLabel: String?
    /// Applied to the main part only, so the shortcut never opens the menu.
    var shortcut: KeyboardShortcut?
    @ViewBuilder var menu: () -> MenuContent
    @ViewBuilder var menuLabel: () -> MenuLabel
    var action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(title: String, icon: String? = nil, controlSize: ControlSize = .regular, fullWidth: Bool = false,
         help: String? = nil, menuHelp: String? = nil, menuAccessibilityLabel: String? = nil,
         shortcut: KeyboardShortcut? = nil,
         @ViewBuilder menu: @escaping () -> MenuContent,
         @ViewBuilder menuLabel: @escaping () -> MenuLabel,
         action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.controlSize = controlSize
        self.fullWidth = fullWidth
        self.help = help
        self.menuHelp = menuHelp
        self.menuAccessibilityLabel = menuAccessibilityLabel
        self.shortcut = shortcut
        self.menu = menu
        self.menuLabel = menuLabel
        self.action = action
    }

    private var height: CGFloat {
        switch controlSize {
        case .mini: 18
        case .small: 20
        case .large: 30
        case .extraLarge: 36
        default: 24
        }
    }

    private var font: Font? {
        switch controlSize {
        case .mini, .small: .callout
        case .large, .extraLarge: .body.weight(.medium)
        default: nil
        }
    }

    private var radius: CGFloat { controlSize == .large || controlSize == .extraLarge ? 7 : 6 }

    var body: some View {
        HStack(spacing: 1) {
            Button(action: action) {
                HStack(spacing: 5) {
                    if let icon { Image(systemName: icon) }
                    Text(title).lineLimit(1).fixedSize()
                }
                .modifier(OptionalFont(font: font))
                .padding(.leading, controlSize == .large || controlSize == .extraLarge ? 14 : 12)
                .padding(.trailing, 10)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .frame(height: height)
                .background(Color.accentColor, in: UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionalShortcut(shortcut: shortcut))
            .modifier(OptionalHelp(text: help))

            Menu(content: menu) {
                menuLabel()
                    .modifier(OptionalFont(font: font))
                    .lineLimit(1).fixedSize()
                    .padding(.horizontal, 9).frame(minWidth: 26).frame(height: height)
                    .background(Color.accentColor.opacity(0.78),
                                in: UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .modifier(OptionalHelp(text: menuHelp))
            .accessibilityLabel(menuAccessibilityLabel ?? "More choices")
        }
        .foregroundStyle(.white)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

extension SplitActionButton where MenuLabel == Image {
    /// The menu part shows a chevron.
    init(title: String, icon: String? = nil, controlSize: ControlSize = .regular, fullWidth: Bool = false,
         help: String? = nil, menuHelp: String? = nil, menuAccessibilityLabel: String? = nil,
         shortcut: KeyboardShortcut? = nil,
         @ViewBuilder menu: @escaping () -> MenuContent, action: @escaping () -> Void) {
        self.init(title: title, icon: icon, controlSize: controlSize, fullWidth: fullWidth, help: help,
                  menuHelp: menuHelp, menuAccessibilityLabel: menuAccessibilityLabel, shortcut: shortcut,
                  menu: menu, menuLabel: { Image(systemName: "chevron.down") }, action: action)
    }
}

private struct OptionalShortcut: ViewModifier {
    var shortcut: KeyboardShortcut?
    func body(content: Content) -> some View {
        if let shortcut { content.keyboardShortcut(shortcut) } else { content }
    }
}

/// Regular size keeps the inherited font, as the Analyze button always did.
private struct OptionalFont: ViewModifier {
    var font: Font?
    func body(content: Content) -> some View {
        if let font { content.font(font) } else { content }
    }
}

private struct OptionalHelp: ViewModifier {
    var text: String?
    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

/// Generate with dub on (docs/Talking-Head-Plan.md, 2c): the main part
/// makes every language ("Generate · 3 languages"), the menu one language,
/// each item with its transcript review state. The states are read off the
/// main actor and again whenever a review or a transcript changes.
/// `generate` gets nil for every language, or the one chosen.
struct GenerateLanguagesButton: View {
    @Environment(AppStore.self) private var store
    var base = "Generate"
    var reelCount = 1
    var icon: String?
    var controlSize: ControlSize = .regular
    var fullWidth = false
    var shortcut: KeyboardShortcut?
    var help: String?
    let videoIDs: [Int64]
    /// The dub languages; the original is in the menu too unless
    /// `includesOriginal` is off (Nano step 4, the original switched off).
    let dubLanguages: [String]
    var includesOriginal = true
    /// A narrow column: "Generate 2" rather than "Generate · 2 languages".
    var compactTitle = false
    /// Languages generated already with nothing changed since.
    var made: Set<LanguageTarget> = []
    let generate: ([LanguageTarget]?) -> Void
    @State private var states: GenerateLanguageMenu.States?

    private struct LoadKey: Equatable {
        var videoIDs: [Int64]
        var languages: [String]
        var reviews: Int
        var transcripts: Int
    }

    var body: some View {
        let items = GenerateLanguageMenu.items(dubLanguages: dubLanguages, includesOriginal: includesOriginal,
                                               videoIDs: videoIDs, states: states, made: made)
        let title = compactTitle ? (items.count > 1 ? "\(base) \(items.count)" : base)
            : GenerateLanguageMenu.mainTitle(base: base, reelCount: reelCount, languageCount: items.count)
        SplitActionButton(title: title, icon: icon, controlSize: controlSize, fullWidth: fullWidth,
                          help: help ?? "Make the original and each dub language: \(items.map(\.target.label).joined(separator: ", "))",
                          menuHelp: "Make one language only; each shows whether its transcript is reviewed",
                          menuAccessibilityLabel: "Choose one language", shortcut: shortcut) {
            Section("Make One Language") {
                ForEach(items) { item in
                    Button { generate([item.target]) } label: {
                        Label(item.title, systemImage: item.systemImage)
                    }
                }
            }
        } action: {
            generate(nil)
        }
        .task(id: LoadKey(videoIDs: videoIDs, languages: dubLanguages, reviews: store.transcriptReviewsVersion,
                          transcripts: store.transcriptCountsVersion)) {
            let read = await store.transcriptReviewState(videos: videoIDs, languages: dubLanguages)
            guard !Task.isCancelled else { return }
            states = read
        }
    }
}
