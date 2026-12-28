import Foundation

/// Which platforms the sidebar's Social group lists, and which of their
/// pages (docs/Social-Menu-Plan.md).
struct SocialMenu: Equatable {
    struct Group: Equatable, Identifiable {
        var platform: ScheduledPost.Platform
        var sections: [SidebarSection]
        var id: ScheduledPost.Platform { platform }
    }

    var groups: [Group] = []
    var showsReport = false
    /// A platform the app supports is still without a connection here.
    var canConnectMore = true

    var isEmpty: Bool { groups.isEmpty }
    var sections: [SidebarSection] { (showsReport ? [.socialReport] : []) + groups.flatMap(\.sections) }

    /// - instagramFollowed: the profile shows any account, connected or not.
    /// - waiting: platforms with an open post in any profile. Schedule covers
    ///   every profile, so their posts must stay in reach.
    init(instagramFollowed: Bool = false, instagramConnected: Bool = false, youTubeConnected: Bool = false,
         waiting: Set<ScheduledPost.Platform> = []) {
        for platform in ScheduledPost.Platform.allCases {
            let connected = platform == .instagram ? instagramConnected : youTubeConnected
            var sections: [SidebarSection] = []
            if connected || (platform == .instagram && instagramFollowed) {
                sections += [.posts(platform), .reports(platform)]
            }
            if connected || waiting.contains(platform) { sections.append(.schedule(platform)) }
            if !sections.isEmpty { groups.append(Group(platform: platform, sections: sections)) }
        }
        showsReport = instagramConnected || youTubeConnected
        canConnectMore = !(instagramConnected && youTubeConnected)
    }

    /// Where a saved page leads now: itself when listed, a listed Schedule
    /// for a Schedule that is not, else Sources.
    func settled(_ section: SidebarSection) -> SidebarSection {
        guard section.isSocial, !sections.contains(section) else { return section }
        if section.isSchedule, let other = sections.first(where: \.isSchedule) { return other }
        return .sources
    }
}

extension SidebarSection {
    static func posts(_ platform: ScheduledPost.Platform) -> SidebarSection { platform == .instagram ? .instagram : .youTubePosts }
    static func reports(_ platform: ScheduledPost.Platform) -> SidebarSection { platform == .instagram ? .instagramReports : .youTubeReports }
    static func schedule(_ platform: ScheduledPost.Platform) -> SidebarSection { platform == .instagram ? .instagramSchedule : .youTubeSchedule }

    var platform: ScheduledPost.Platform? {
        switch self {
        case .instagram, .instagramReports, .instagramSchedule, .schedule: .instagram
        case .youTubePosts, .youTubeReports, .youTubeSchedule: .youtube
        default: nil
        }
    }
    var isSchedule: Bool { [.instagramSchedule, .youTubeSchedule, .schedule].contains(self) }
    var isSocial: Bool { platform != nil || self == .socialReport }
}
