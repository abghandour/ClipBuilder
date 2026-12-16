import SwiftUI

/// Two buttons in one shape. The label runs every missing analysis step;
/// the number on the right is how many are missing and opens the list, where
/// one step can be run on its own.
struct AnalyzeStepsButton: View {
    struct Item: Identifiable {
        var step: AnalysisSteps.Step
        /// Files missing this step; nil beside a single file's button.
        var files: Int?
        var id: AnalysisSteps.Step { step }
    }

    var title: String
    /// The number on the right: the missing steps this button would run.
    var count: Int
    var items: [Item]
    var help: String
    var runAll: () -> Void
    var run: (AnalysisSteps.Step) -> Void

    var body: some View {
        SplitActionButton(title: title, help: help,
                          menuHelp: "\(count) missing step\(count == 1 ? "" : "s"): choose one to run only that step",
                          menuAccessibilityLabel: "\(count) missing step\(count == 1 ? "" : "s")") {
            Section("Missing steps") {
                ForEach(items) { item in
                    Button(item.files.map { "\(item.step.title) (\($0) file\($0 == 1 ? "" : "s"))" } ?? item.step.title) {
                        run(item.step)
                    }
                    .help(item.step.detail)
                }
            }
        } menuLabel: {
            Text("\(count)").monospacedDigit().fontWeight(.semibold)
        } action: {
            runAll()
        }
    }
}
