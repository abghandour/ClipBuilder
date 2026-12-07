import Foundation

nonisolated enum ReelModelScoring {
  static func criticLines(
    config: AIConfig, store: ReelModelStore, traits: ReelTraits?,
    frames: [Data], trainer: any ReelModelTrainer = CreateMLReelModelTrainer(),
    printer: any TasteFeaturePrinter = VisionTasteFeaturePrinter()
  ) async throws -> [String] {
    var lines: [String] = []
    if let predictor = try? store.predictor(item: .outcome, config: config, trainer: trainer),
      let traits
    {
      let report = store.report(.outcome)
      let origin = report?.origin ?? "Local outcome model"
      lines.append(
        "[\(origin) v\(report?.version ?? 1)] "
          + ReelOutcomeModel.predictedLine(try predictor.predict(traits.features)))
    }
    if let predictor = try? store.predictor(item: .taste, config: config, trainer: trainer),
      !frames.isEmpty
    {
      var scores: [Double] = []
      for frame in frames {
        if let score = try await TasteSimilarity.score(image: frame, predictor: predictor, printer: printer) {
          scores.append(score)
        }
      }
      if !scores.isEmpty {
        lines.append(
          "Looks like ours: \((ReelTraitExtractor.average(scores) * 100).formatted(.number.precision(.fractionLength(0))))%"
        )
      }
    }
    return lines
  }
}
