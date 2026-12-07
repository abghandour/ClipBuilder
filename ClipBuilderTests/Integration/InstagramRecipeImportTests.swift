import Foundation
import ImageIO
import CoreText
import Testing
@testable import Clip_Builder

/// One-off: writes recipes modelled on downloaded Instagram reels into a copy
/// of a profile, with each reel's frames as the recipe's snapshots. Off
/// unless CLIPBUILDER_RECIPE_PROFILE names the profile JSON to read;
/// CLIPBUILDER_RECIPE_OUT gets the new profile JSON, CLIPBUILDER_RECIPE_REELS
/// is the folder with the reels (NN_<shortcode>.mp4) and
/// CLIPBUILDER_RECIPE_FRAMES the folder the frames are written to.
@Suite("Instagram recipe import",
       .enabled(if: ProcessInfo.processInfo.environment["CLIPBUILDER_RECIPE_PROFILE"] != nil))
struct InstagramRecipeImportTests {
    struct Source {
        var name: String
        var kind: String
        var shortcode: String
        var description: String
        /// Seconds into the reel for hook, words, signature and end.
        var frames: [(String, Double)]
        var settings: [String: JSONSetting]
    }

    static let pgCapsID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E901")!
    static let pgPreferredID = "D388EE1B-1C9E-48C3-BC99-593790B107E5"

    /// The plain caption line most reels use: white bold capitals, a few
    /// words at a time, soft shadow, no animation or emphasis.
    static func pgCaps() throws -> NamedCaptionStyle {
        let json = """
        {"alignment":"center","animation":"none","bg_color":"#000000","bg_on":false,"color":"#ffffff",
         "decor":{"maxWidthFrac":0.86,"shadowBlur":0.06,"shadowColor":"#000000","shadowOn":true,
                  "shadowOpacity":0.55,"shadowStyle":"soft","shadowX":0,"shadowY":-0.02},
         "emoji":false,"emphasis":"none","font":"HelveticaNeue-Bold","highlight":"none",
         "letter_spacing":0.5,"position":"middle","reveal":"none","reveal_motion":false,
         "shadow":true,"stroke_width":0,"text_decor":{"italic":false,"size":48},
         "uppercase":true,"weight":"bold","words_per_page":4}
        """
        let style = try JSONDecoder().decode(CaptionStyle.self, from: Data(json.utf8))
        return NamedCaptionStyle(id: pgCapsID, name: "PG Caps", style: style)
    }

    static let pgSubtitlesID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E902")!
    static let pgRedBarID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E911")!
    static let pgRedBarTeamID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E912")!

    /// The smaller subtitle line of the explainer reels, low on the frame.
    static func pgSubtitles() throws -> NamedCaptionStyle {
        var named = try pgCaps()
        named.id = pgSubtitlesID
        named.name = "PG Subtitles"
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(named.style)) as? [String: Any] ?? [:]
        json["position"] = "custom:0.5,0.76"
        json["text_decor"] = ["italic": false, "size": 38]
        json["words_per_page"] = 5
        named.style = try JSONDecoder().decode(CaptionStyle.self, from: JSONSerialization.data(withJSONObject: json))
        return named
    }

    /// The red-bar plate: name in condensed white capitals over a second line,
    /// a red bar down the left edge, no box.
    static func redBar(second: String, color: String, imagesDirectory: String) -> TagStyle {
        var name = TagLineStyle(field: "Name", font: "Bebas Neue", scale: 1, color: "#ffffff", bold: false, uppercase: true)
        name.fontOverride = "Bebas Neue"
        var line = TagLineStyle(field: second, font: "Bebas Neue", scale: 0.62, color: color, bold: false, uppercase: true)
        line.fontOverride = "Bebas Neue"
        var style = TagStyle(name: name, description: line, alignment: "leading", bgOn: false, cornerRadius: 0,
                             images: [TagImage(id: UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E921")!,
                                               path: imagesDirectory + "/PG Red Bar.png", x: 0.012, y: 0.5,
                                               width: 0.03, opacity: 1, behindText: false)])
        style.decor = TextDecor()
        style.decor?.shadowOn = true
        style.decor?.shadowOpacity = 0.45
        return style
    }

    static func tagStyles(imagesDirectory: String) -> [NamedTagStyle] {
        [NamedTagStyle(id: pgRedBarID, name: "PG Red Bar",
                       style: redBar(second: "Instagram", color: "#ffffff", imagesDirectory: imagesDirectory)),
         NamedTagStyle(id: pgRedBarTeamID, name: "PG Red Bar · Team",
                       style: redBar(second: "Team", color: "#E0201B", imagesDirectory: imagesDirectory))]
    }

    /// Overlay templates seen in the reels, as stored JSON.
    static func overlays(imagesDirectory: String) -> [String: String] {
        let logo = imagesDirectory + "/PG Logo White.png", fade = imagesDirectory + "/PG Bottom Fade.png"
        func image(_ path: String, x: Double, y: Double, w: Double) -> String {
            ##"{"path":"\##(path)","x_frac":\##(x),"y_frac":\##(y),"w_frac":\##(w),"start_time":0,"end_time":3,"unbounded":true,"opacity":1,"trans_in":"cut","trans_out":"cut"}"##
        }
        let shadow = ##""decor":{"shadowOn":true,"shadowOpacity":0.5,"shadowStyle":"soft"}"##
        return [
            "PG Logo": ##"{"texts":[],"images":[\##(image(logo, x: 0.5, y: 0.882, w: 0.49))]}"##,
            "PG Logo Fade": ##"{"texts":[],"images":[\##(image(fade, x: 0.5, y: 0.858, w: 1.0)),\##(image(logo, x: 0.5, y: 0.882, w: 0.49))]}"##,
            "PG Logo Small Top": ##"{"texts":[],"images":[\##(image(logo, x: 0.5, y: 0.035, w: 0.2))]}"##,
            "Hook Headline": ##"{"images":[],"texts":[{"text":"PRATES SAYS ROUND\nHE WILL KO MAKHACHEV","dynamic":true,"fontfamily":"Bebas Neue","fontsize":104,"fontcolor":"#ffffff","alignment":"center","position":"top","x_frac":0.5,"y_frac":0.145,"w_frac":0.74,"h_frac":0.13,"start_time":0,"end_time":3,"unbounded":true,"trans_in":"cut","trans_out":"cut","box_opacity":0,\##(shadow)}]}"##,
            "Lesson Title": ##"{"images":[],"texts":[{"text":"ANDRÉ DIDA ENSINA\nFINTA DE QUEDA\nCOM OVERHAND","dynamic":true,"fontfamily":"Montserrat","bold":true,"fontsize":80,"fontcolor":"#ffffff","alignment":"center","position":"bottom","x_frac":0.5,"y_frac":0.73,"w_frac":0.8,"h_frac":0.15,"start_time":0,"end_time":3.5,"unbounded":false,"trans_in":"cut","trans_out":"fade","box_opacity":0,\##(shadow)}]}"##,
            "Quote Headline": ##"{"images":[],"texts":[{"text":"BOXING\nPAYS\nBETTER","dynamic":true,"fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#ffffff","alignment":"left","position":"middle","x_frac":0.49,"y_frac":0.58,"w_frac":0.8,"h_frac":0.3,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)},{"text":"\u201C","fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#E0201B","position":"middle","x_frac":0.055,"y_frac":0.47,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0},{"text":"\u201D","fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#E0201B","position":"middle","x_frac":0.93,"y_frac":0.7,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0}]}"##,
        ]
    }

    static func sources() -> [Source] {
        let portrait = RecipeStarters.render(.portrait1080)
        func common(_ extra: [String: JSONSetting]) -> [String: JSONSetting] {
            RecipeStarters.baseline.merging([
                "renderSettings": portrait, "addCaptions": .bool(true), "captionStyleID": .string(pgCapsID.uuidString),
                "enableTextOverlays": .bool(false), "includeWatermark": .bool(true), "includeHeadline": .bool(false),
                "includeOutro": .bool(false), "includeOutroBumper": .bool(false), "transitionChoice": .string("cut"),
                "useMusic": .bool(false), "muteSource": .bool(false), "useBRoll": .bool(true),
                "watermarkOverlayTemplate": .string("PG Logo"), "nameTagStyleID": .string(pgRedBarID.uuidString),
            ]) { _, new in new }.merging(extra) { _, new in new }
        }
        return [
            Source(name: "Remote Interview · Split", kind: "Interview", shortcode: "DduUr3cS1fC",
                   description: "Guest on top, Marcello below, white capitals on the seam, red-bar name tags, gym B-roll cut in full screen and the logo at the bottom. Like @peacegrappler_podcast's Radni Barcelos, Vitor Petrino, Melissa Gatto and Vinicius Reviravolta reels.",
                   frames: [("hook", 1.7), ("words", 15), ("signature", 8.5), ("end", 23)],
                   settings: common([
                       "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .layout, layout: "Split")),
                       "captionPosition": .string("middle"), "nameTags": .bool(true),
                       "targetDurationSeconds": .number(25),
                   ])),
            Source(name: "Remote Interview · Four Up", kind: "Interview", shortcode: "Dd2DBUzSFCR",
                   description: "Four video calls in a 2×2 grid, white capitals across the middle, name tags on each tile, a training clip to close and the logo at the bottom. Like @peacegrappler_podcast's Modestino and Tiwi Santos reel.",
                   frames: [("hook", 5.5), ("words", 9), ("signature", 15.5), ("end", 12)],
                   settings: common([
                       "formatPreset": .string("podcast"),
                       "framing": RecipeStarters.framing(Framing(subject: .layout, layout: "2x2 Grid")),
                       "captionPosition": .string("middle"), "nameTags": .bool(true),
                       "targetDurationSeconds": .number(17),
                   ])),
            Source(name: "Solo Story · B-Roll", kind: "Interview", shortcode: "DchSiy_SVJw",
                   description: "One fighter telling the story to camera, full screen, cut with training and fight-week B-roll; white capitals low on the frame, a red-bar name tag and the logo under a dark fade. Like @peacegrappler_podcast's Caio Borralho reel.",
                   frames: [("hook", 8), ("words", 20), ("signature", 26), ("end", 41)],
                   settings: common([
                       "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, speakerShot: .talker)),
                       "captionPosition": .string("custom:0.5,0.78"), "nameTags": .bool(true),
                       "watermarkOverlayTemplate": .string("PG Logo Fade"),
                       "targetDurationSeconds": .number(45),
                   ])),
            Source(name: "Studio Podcast · Cutaways", kind: "Podcast", shortcode: "Dd9xWPnSg6T",
                   description: "The in-studio conversation full screen, cutting to whoever talks, with rankings and fighter graphics laid over the lower half; white capitals in the middle and the logo at the bottom. Like @peacegrappler_podcast's Johnny Walker reel.",
                   frames: [("hook", 0.7), ("words", 3.5), ("signature", 5), ("end", 9.5)],
                   settings: common([
                       "formatPreset": .string("podcast"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, moves: .cuts, speakerShot: .talker)),
                       "captionPosition": .string("middle"), "nameTags": .bool(true),
                       "targetDurationSeconds": .number(12),
                   ])),
            Source(name: "Hook Title · Kinetic Captions", kind: "Interview", shortcode: "DgOf-5iBrKs",
                   description: "Opens on Marcello's question under a two-line headline, then the guest's answer full screen with PG Preferred captions: words build in one at a time, the key word large and glowing, red highlights. Like @peacegrappler_podcast's Prates reel.",
                   frames: [("hook", 0.8), ("words", 3), ("signature", 5.5), ("end", 11.5)],
                   settings: common([
                       "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, speakerShot: .talker)),
                       "captionStyleID": .string(pgPreferredID), "includeWatermark": .bool(false), "nameTags": .bool(false), "useBRoll": .bool(false),
                       "includeHeadline": .bool(true),
                       "targetDurationSeconds": .number(13),
                   ])),
            Source(name: "Technique Lesson", kind: "Training", shortcode: "DeAWLoLyAdx",
                   description: "A coach teaching one move in the gym: a three-line title over the first shot naming the coach and the technique, then the demonstration from several angles with its own sound, no captions, the logo at the bottom. Like @peacegrappler_podcast's André Dida reel.",
                   frames: [("hook", 0.5), ("words", 8), ("signature", 13), ("end", 20)],
                   settings: common([
                       "formatPreset": .string("mma-technique"),
                       "framing": RecipeStarters.framing(Framing(subject: .centerStage)),
                       "addCaptions": .bool(false), "includeHeadline": .bool(true), "useBRoll": .bool(false),
                       "targetDurationSeconds": .number(26),
                   ])),
            Source(name: "Story Explainer · Quote Cards", kind: "Podcast", shortcode: "DeejJWJSaqS",
                   description: "A topic told through the studio interview and fight footage: a quoted headline over the opening shot, small white capitals as subtitles in the speakers' own language, B-roll and stills between the answers, the logo small at the top. Like @peacegrappler_podcast's boxing-pays-better reel.",
                   frames: [("hook", 1), ("words", 9), ("signature", 7.5), ("end", 15.8)],
                   settings: common([
                       "formatPreset": .string("compilation"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, speakerShot: .talker)),
                       "captionStyleID": .string(pgSubtitlesID.uuidString), "includeHeadline": .bool(true), "nameTags": .bool(false),
                       "watermarkOverlayTemplate": .string("PG Logo Small Top"),
                       "targetDurationSeconds": .number(17),
                   ])),
        ]
    }

    static func id(_ shortcode: String) -> String { "instagram-\(shortcode.lowercased())" }

    @Test("write the Instagram recipes into a profile copy", .timeLimit(.minutes(10)))
    func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let input = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_RECIPE_PROFILE"]))
        let output = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_RECIPE_OUT"]))
        let reels = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_RECIPE_REELS"]))
        let frames = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_RECIPE_FRAMES"]))
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        var profile = try JSONDecoder().decode(BrandProfile.self, from: Data(contentsOf: input))
        let files = try FileManager.default.contentsOfDirectory(atPath: reels.path)
        // reels.json beside the folder: [{code, taken_at, ...}] from the download.
        let listing = try JSONSerialization.jsonObject(
            with: Data(contentsOf: reels.deletingLastPathComponent().appendingPathComponent("reels.json"))) as? [[String: Any]] ?? []
        let postedAt = Dictionary(listing.compactMap { item -> (String, TimeInterval)? in
            guard let code = item["code"] as? String, let taken = (item["taken_at"] as? NSNumber)?.doubleValue else { return nil }
            return (code, taken)
        }, uniquingKeysWith: { first, _ in first })

        let now = Date()
        var recipes: [VideoRecipe] = []
        for source in Self.sources() {
            let file = try #require(files.first { $0.hasSuffix("_\(source.shortcode).mp4") })
            let video = reels.appendingPathComponent(file)
            let id = Self.id(source.shortcode)
            for (role, time) in source.frames {
                let destination = frames.appendingPathComponent(
                    RecipeSourceReel.frameURL(recipeID: id, role: role).lastPathComponent)
                _ = try await FFmpeg.run(["-y", "-v", "error", "-ss", String(time), "-i", video.path,
                                          "-frames:v", "1", "-vf", "scale=540:-2", "-q:v", "3", destination.path])
                #expect(FileManager.default.fileExists(atPath: destination.path), "\(file) at \(time)")
            }
            let reel = RecipeSourceReel(permalink: "https://www.instagram.com/reel/\(source.shortcode)/",
                                        account: "peacegrappler_podcast",
                                        postedAt: postedAt[source.shortcode].map(Date.init(timeIntervalSince1970:)),
                                        roles: source.frames.map(\.0))
            recipes.append(VideoRecipe(id: id, name: source.name, kind: source.kind, description: source.description,
                                       settings: VideoRecipes.recipeFields(source.settings),
                                       asks: ["targetDurationSeconds"], sourceReel: reel, createdAt: now))
        }

        // Replace every recipe; the starter set stays marked as seeded so
        // the deleted starters are not added back.
        profile.videoRecipes = VideoRecipes.sorted(recipes)
        profile.startersVersion = max(profile.startersVersion ?? 0, RecipeStarters.version)
        // Caption looks the reels use and the profile lacked; the rest stay.
        let added = [try Self.pgCaps(), try Self.pgSubtitles()]
        let addedIDs = Set(added.map(\.id))
        profile.captionStyles = (profile.captionStyles ?? []).filter { !addedIDs.contains($0.id) } + added
        // Named text styles nothing links to any more (the overlays that did are replaced).
        let linked = Set((profile.captionStyles ?? []).compactMap(\.style.sharedStyleID))
        profile.textStyles = profile.textStyles?.filter { linked.contains($0.id.uuidString) }
        // Name tags: the red-bar plate, as the default too.
        let imagesDirectory = try #require(environment["CLIPBUILDER_RECIPE_IMAGES"])
        let tags = Self.tagStyles(imagesDirectory: imagesDirectory)
        profile.tagStyles = tags
        profile.tagStyle = tags[0].style
        // Overlay templates go to their own folder, decoded first so a bad one fails here.
        let overlayFolder = URL(fileURLWithPath: try #require(environment["CLIPBUILDER_RECIPE_OVERLAYS"]))
        try FileManager.default.createDirectory(at: overlayFolder, withIntermediateDirectories: true)
        let preview = environment["CLIPBUILDER_RECIPE_PREVIEW"].map(URL.init(fileURLWithPath:))
        // The app registers the profile's fonts at launch; the test host does not.
        if let local = environment["CLIPBUILDER_RECIPE_IMAGES_LOCAL"] {
            let fonts = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: local), includingPropertiesForKeys: nil)
                .filter { ["otf", "ttf"].contains($0.pathExtension.lowercased()) }
            CTFontManagerRegisterFontURLs(fonts as CFArray, .process, true, nil)
        }
        for (name, json) in Self.overlays(imagesDirectory: imagesDirectory) {
            let composition = try JSONDecoder().decode(OverlayComposition.self, from: Data(json.utf8))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(composition).write(to: overlayFolder.appendingPathComponent(ProfileStore.sanitize(name) + ".json"))
            // Each text on a full 1080×1920 canvas, for laying over a reel frame.
            if let preview {
                try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
                let renderer = TextOverlayRenderer(videoWidth: 1080, videoHeight: 1920, safeArea: nil)
                for (index, text) in composition.texts.enumerated() {
                    let url = try renderer.render(text, to: preview)
                    try? FileManager.default.removeItem(at: preview.appendingPathComponent("\(name)-\(index).png"))
                    try FileManager.default.moveItem(at: url, to: preview.appendingPathComponent("\(name)-\(index).png"))
                }
            }
        }
        if let preview, let local = environment["CLIPBUILDER_RECIPE_IMAGES_LOCAL"] {
            for tag in Self.tagStyles(imagesDirectory: local) {
                let image = try TagPreviewImage.render(style: tag.style).image
                let destination = CGImageDestinationCreateWithURL(
                    preview.appendingPathComponent("tag-\(tag.name).png") as CFURL, "public.png" as CFString, 1, nil)!
                CGImageDestinationAddImage(destination, image, nil)
                #expect(CGImageDestinationFinalize(destination))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: output, options: .atomic)
    }
}
