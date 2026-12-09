import SwiftUI

/// Fight Moments in Express Fight metrics: the strip across the whole fight
/// (crowd loudness, a tick per scored action, a numbered star per moment)
/// and the header line of a moment's band in the action grid.
/// See docs/Fight-Moments-Plan.md.
struct FightMomentStrip: View {
    let duration: Double
    /// Per-second loudness in dB; empty draws no waveform.
    let loudness: [Double]
    let actionTimes: [Double]
    let moments: [FightMoment]
    var selected: Int64?
    let select: (FightMoment) -> Void

    static let height: CGFloat = 46

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let span = max(duration, 1)
            let x = { (time: Double) -> CGFloat in CGFloat(min(max(time / span, 0), 1)) * width }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Theme.mediaRadius).fill(.quaternary.opacity(0.4))
                ForEach(moments) { moment in
                    Rectangle()
                        .fill(Color.yellow.opacity(moment.id == selected ? 0.32 : 0.16))
                        .frame(width: max(2, x(moment.end) - x(moment.start)), height: Self.height)
                        .offset(x: x(moment.start))
                }
                waveform(width: width, x: x)
                    .fill(Color.secondary.opacity(0.45))
                    .allowsHitTesting(false)
                Path { path in
                    for time in actionTimes {
                        path.move(to: CGPoint(x: x(time), y: Self.height - 7))
                        path.addLine(to: CGPoint(x: x(time), y: Self.height - 1))
                    }
                }
                .stroke(Color.primary.opacity(0.55), lineWidth: 1)
                .allowsHitTesting(false)
                ForEach(moments) { moment in
                    // Everything before `position`, which grows the view to the whole strip.
                    FightMomentStar(rank: moment.rank, selected: moment.id == selected)
                        .contentShape(Rectangle())
                        .onTapGesture { select(moment) }
                        .help("★\(moment.rank) \(moment.title) · \(moment.start.timecode)–\(moment.end.timecode)\n\(moment.reason)")
                        .accessibilityElement()
                        .accessibilityLabel("Moment \(moment.rank): \(moment.title)")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { select(moment) }
                        .position(x: min(max(x((moment.start + moment.end) / 2), 14), width - 14), y: 13)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.mediaRadius))
        }
        .frame(height: Self.height)
        .help("The whole fight: the grey wave is how loud the crowd gets, ticks are scored actions, stars are moments. Click a star to select its actions.")
    }

    /// The loudness between the fight's median and its loudest second, as a
    /// filled wave along the bottom.
    private func waveform(width: CGFloat, x: (Double) -> CGFloat) -> Path {
        Path { path in
            guard loudness.count > 4, let top = loudness.max() else { return }
            let floor = loudness.sorted()[loudness.count / 2]
            let range = max(top - floor, 1)
            let baseline = Self.height
            path.move(to: CGPoint(x: 0, y: baseline))
            for (second, level) in loudness.enumerated() {
                let height = CGFloat(min(max((level - floor) / range, 0), 1)) * (Self.height - 18)
                path.addLine(to: CGPoint(x: x(Double(second) + 0.5), y: baseline - height))
            }
            path.addLine(to: CGPoint(x: x(Double(loudness.count)), y: baseline))
            path.closeSubpath()
        }
    }
}

/// A star with the moment's rank.
struct FightMomentStar: View {
    let rank: Int
    var selected = false

    var body: some View {
        HStack(spacing: 1) {
            Image(systemName: "star.fill").foregroundStyle(.yellow)
            Text("\(rank)").monospacedDigit().fontWeight(.bold)
        }
        .font(.caption)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(selected ? Color.accentColor : Color.black.opacity(0.55), in: Capsule())
        .foregroundStyle(.white)
        .contentShape(Capsule())
    }
}

/// The first line of a moment's band in the action grid: rank, title,
/// time, score and the evidence, with Add Pick.
struct FightMomentHeader: View {
    let moment: FightMoment
    var picked = false
    /// False when a later scoring pass left no action in the moment's range.
    var canAdd = true
    let select: () -> Void
    let add: () -> Void

    var body: some View {
        HStack(spacing: Theme.spaceS) {
            FightMomentStar(rank: moment.rank)
            Image(systemName: FightMoments.symbol(kind: moment.kind)).foregroundStyle(.secondary)
            Text(moment.title).fontWeight(.semibold).lineLimit(1).truncationMode(.tail)
            Text("\(moment.start.timecode)–\(moment.end.timecode)").monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
            Text(String(format: "%.1f", moment.score)).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).fixedSize()
                .help(moment.judged ? "The model's score out of 10" : "Score from the crowd, commentary and actions alone")
            Spacer(minLength: Theme.spaceXS)
            signal("figure.boxing", moment.action, "Action")
            signal("person.3.fill", moment.crowd, "Crowd")
            signal("mic.fill", moment.commentary, "Commentary")
            Button(action: add) {
                Text(picked ? "Added" : "Add Pick").lineLimit(1).fixedSize()
            }
            .controlSize(.small)
            .disabled(picked || !canAdd)
            .help(picked ? "Every action of this moment is in a pick"
                  : canAdd ? "Add this moment as one pick" : "No scored action is left in this moment. Find Again to match the new scoring.")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, Theme.spaceS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .help(moment.reason)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Moment \(moment.rank): \(moment.title), \(moment.reason)")
        .accessibilityAction(named: "Select") { select() }
        .accessibilityAction(named: "Add Pick") { if !picked && canAdd { add() } }
    }

    /// One kind of evidence, brighter the stronger it is.
    private func signal(_ symbol: String, _ value: Double, _ label: String) -> some View {
        Image(systemName: symbol)
            .font(.caption)
            .foregroundStyle(Color.yellow.opacity(0.25 + 0.75 * min(max(value, 0), 1)))
            .frame(width: 16)
            .help("\(label): \(Int((value * 100).rounded()))%")
            .accessibilityLabel("\(label) \(Int((value * 100).rounded())) percent")
    }
}
