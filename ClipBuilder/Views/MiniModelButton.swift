import SwiftUI

/// The gear beside a Mini control that uses an AI model: a popover with the
/// provider and model for that job. With `models`, the choice is saved with
/// these settings and their recipe (`AITaskRouting`); without, it is the
/// shared task routing (Settings → AI).
struct MiniModelButton: View {
    @Environment(AppStore.self) private var store
    /// AI task keys (`AITask` raw values), most important first.
    let tasks: [String]
    var models: Binding<[String: String]?>? = nil
    @State private var showing = false

    private func summary(_ task: String) -> String {
        if let route = AITaskRouting.route(models?.wrappedValue?[task]) {
            return "\(AICatalog.provider(route.provider)?.label ?? route.provider) · \(AICatalog.modelDisplayName(route.model)) (this recipe)"
        }
        return TaskModelPickers.routingSummary(task: task, config: store.effectiveAIConfig)
    }

    private var labels: String {
        tasks.map { AICatalog.taskLabels[$0] ?? $0 }.joined(separator: ", ")
    }

    var body: some View {
        Button("AI model for \(labels)", systemImage: "gearshape") { showing = true }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderlessHover)
            .help("Choose the AI model for: \(labels). Now: "
                  + tasks.map(summary).joined(separator: "; "))
            .popover(isPresented: $showing, arrowEdge: .trailing) { MiniModelPanel(tasks: tasks, models: models) }
    }
}

/// The model choices themselves, for a menu item that opens them.
struct MiniModelPanel: View {
    let tasks: [String]
    var models: Binding<[String: String]?>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spaceM) {
            Text("AI model").font(.headline)
            TaskModelPickers(tasks: tasks, labelWidth: 150, menuWidth: 300, overrides: models)
            if let models {
                HStack(spacing: Theme.spaceS) {
                    FormCaption("Saved with these settings and the recipe. Other runs use Settings → AI.")
                    Spacer(minLength: 0)
                    Button("Use Settings → AI") {
                        var choices = models.wrappedValue ?? [:]
                        for task in tasks { choices[task] = nil }
                        models.wrappedValue = choices.isEmpty ? nil : choices
                    }
                    .controlSize(.small).lineLimit(1).fixedSize()
                    .disabled(!tasks.contains { models.wrappedValue?[$0] != nil })
                }
            } else {
                FormCaption("Remembered for every run and used wherever the app does this job.")
            }
        }
        .padding(Theme.spaceL)
        .frame(width: 520)
    }
}
