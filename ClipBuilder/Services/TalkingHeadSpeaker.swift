import Foundation

/// Who a Talking Head video's one speaker is when nobody picked them: the
/// profile's default speaker, else its only non-hidden person.
nonisolated enum TalkingHeadSpeaker {
    /// The person to assign, and whether the profile named them (`true`) or
    /// they are the only candidate (`false`). nil leaves the video
    /// unassigned until someone is picked in the transcript sheet or Nano.
    static func resolve(defaultKey: String?, people: [PersonRecord]) -> (person: PersonRecord, chosen: Bool)? {
        if let key = defaultKey?.trimmingCharacters(in: .whitespaces), !key.isEmpty,
           let person = people.first(where: { $0.key == key }) {
            return (person, true)
        }
        let visible = people.filter { !$0.hidden }
        return visible.count == 1 ? (visible[0], false) : nil
    }

    /// The `vip_source` written with the assignment.
    static func vipSource(chosen: Bool) -> String { chosen ? "user" : "rules" }
}
