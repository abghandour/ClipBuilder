import Foundation
import SwiftUI

/// Guards the Sources table's stored column layout (`sources.table.columns`).
/// On 2026-12-15 every column was saved at about 35,000 pt: the table had
/// been laid out roughly 174,000 pt wide once, AppKit spread that width over
/// the resizable columns, and from then on File alone filled the pane. A
/// layout with an absurd width is dropped, so the table goes back to its
/// declared column widths; order and visibility go with it.
nonisolated enum SourcesTableColumns {
    /// No Sources column is ever dragged wider than this.
    static let maxWidth: Double = 4000

    /// The customization, or the default one when any stored column width
    /// is absurd (over `maxWidth`, negative, or not finite).
    static func sanitized<Row>(_ customization: TableColumnCustomization<Row>) -> TableColumnCustomization<Row> {
        guard let data = try? JSONEncoder().encode(customization) else {
            // JSONEncoder refuses non-finite numbers: a width of inf or NaN.
            return TableColumnCustomization<Row>()
        }
        return hasAbsurdWidth(json: data) ? TableColumnCustomization<Row>() : customization
    }

    /// The defaults key `AnalyzeView` keeps the layout under.
    static let defaultsKey = "sources.table.columns"

    /// Drops a stored layout with an absurd width from `defaults` before any
    /// Table reads it (review13 #8): reset after the Table is built, AppKit
    /// keeps the columns it already laid out and writes them back. Reads one
    /// small value; returns true when it removed one.
    @discardableResult
    static func dropAbsurdStoredLayout(in defaults: UserDefaults = .standard, key: String = defaultsKey) -> Bool {
        let data: Data
        switch defaults.object(forKey: key) {
        case let stored as Data: data = stored
        case let stored as String: data = Data(stored.utf8)
        case nil: return false
        default: data = Data()
        }
        guard hasAbsurdWidth(json: data) else { return false }
        defaults.removeObject(forKey: key)
        return true
    }

    /// True when the encoded customization holds a `currentWidth` that no
    /// real layout produces. Unreadable JSON counts as absurd.
    static func hasAbsurdWidth(json data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return true
        }
        return containsAbsurdWidth(object)
    }

    private static func containsAbsurdWidth(_ object: Any) -> Bool {
        if let dictionary = object as? [String: Any] {
            for (key, value) in dictionary {
                if key == "currentWidth" {
                    guard let width = (value as? NSNumber)?.doubleValue,
                          width.isFinite, width >= 0, width <= maxWidth else { return true }
                } else if containsAbsurdWidth(value) {
                    return true
                }
            }
            return false
        }
        if let array = object as? [Any] {
            return array.contains(where: containsAbsurdWidth)
        }
        return false
    }
}
