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
        /// Further kinds it is offered for (a podcast recording cut as an interview reel).
        var alsoKinds: [String] = []
    }

    static let pgCapsID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E901")!
    static let pgPreferredID = "D388EE1B-1C9E-48C3-BC99-593790B107E5"

    /// The plain caption line most reels use: white bold capitals, a few
    /// words at a time, a thin dark outline and soft shadow, no animation or emphasis.
    static func pgCaps() throws -> NamedCaptionStyle {
        let json = """
        {"alignment":"center","animation":"none","bg_color":"#000000","bg_on":false,"color":"#ffffff",
         "decor":{"maxWidthFrac":0.86,"shadowBlur":0.06,"shadowColor":"#000000","shadowOn":true,
                  "shadowOpacity":0.55,"shadowStyle":"soft","shadowX":0,"shadowY":-0.02,
                  "strokeOn":true,"strokeColor":"#000000","strokeOpacity":0.9},
         "emoji":false,"emphasis":"none","font":"HelveticaNeue-Bold","highlight":"none",
         "letter_spacing":0.5,"position":"middle","reveal":"none","reveal_motion":false,
         "shadow":true,"stroke_width":2,"text_decor":{"italic":false,"size":42},
         "uppercase":true,"weight":"bold","words_per_page":4}
        """
        let style = try JSONDecoder().decode(CaptionStyle.self, from: Data(json.utf8))
        return NamedCaptionStyle(id: pgCapsID, name: "PG Caps", style: style)
    }

    static let pgSubtitlesID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E902")!
    static let pgRedBarID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E911")!
    static let pgRedBarRightID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E913")!

    /// The smaller subtitle line of the explainer reels, low on the frame.
    static func pgSubtitles() throws -> NamedCaptionStyle {
        var named = try pgCaps()
        named.id = pgSubtitlesID
        named.name = "PG Subtitles"
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(named.style)) as? [String: Any] ?? [:]
        json["position"] = "custom:0.5,0.76"
        json["text_decor"] = ["italic": false, "size": 38]
        json["words_per_page"] = 5
        // A sharp dark bar behind lighter text; no shadow or outline inside it.
        json["font"] = "HelveticaNeue-Medium"
        json["weight"] = "regular"
        json["shadow"] = false
        json["stroke_width"] = 0
        json["bg_on"] = true
        json["bg_color"] = "#000000"
        var decor = json["decor"] as? [String: Any] ?? [:]
        decor["shadowOn"] = false
        decor["strokeOn"] = false
        decor["bgOn"] = true
        decor["bgColor"] = "#000000"
        decor["bgOpacity"] = 0.78
        decor["bgRadius"] = 0
        json["decor"] = decor
        named.style = try JSONDecoder().decode(CaptionStyle.self, from: JSONSerialization.data(withJSONObject: json))
        return named
    }

    static let pgCapsRedID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E903")!
    static let pgCapsCompactID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E904")!
    static let pgSubtitlesLandscapeID = UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E905")!

    /// The 16:9 trailers' subtitles: one thin, widely tracked white line on
    /// the bottom edge, no box. Caption sizes scale with the frame's width,
    /// so on a 1920-wide frame the smallest size is already large.
    static func pgSubtitlesLandscape() throws -> NamedCaptionStyle {
        try variant(of: pgCaps(), id: pgSubtitlesLandscapeID, name: "PG Subtitles · Landscape") { json in
            json["position"] = "custom:0.5,0.93"
            json["font"] = "HelveticaNeue-Light"
            json["weight"] = "regular"
            json["text_decor"] = ["italic": false, "size": 24]
            json["letter_spacing"] = 4
            json["stroke_width"] = 0
            json["words_per_page"] = 6
            var decor = json["decor"] as? [String: Any] ?? [:]
            decor["strokeOn"] = false
            decor["shadowOpacity"] = 0.7
            json["decor"] = decor
        }
    }

    /// PG Caps with the spoken word swept red while the line stays up.
    static func pgCapsRed() throws -> NamedCaptionStyle {
        try variant(of: pgCaps(), id: pgCapsRedID, name: "PG Caps · Red Highlight") { json in
            json["highlight"] = "color"
            json["highlight_color"] = "#E0201B"
            json["text_decor"] = ["italic": false, "size": 52]
            json["words_per_page"] = 4
        }
    }

    /// Smaller PG Caps, five or six words a page (the YouTube promo reels).
    static func pgCapsCompact() throws -> NamedCaptionStyle {
        try variant(of: pgCaps(), id: pgCapsCompactID, name: "PG Caps · Compact") { json in
            json["text_decor"] = ["italic": false, "size": 34]
            json["words_per_page"] = 6
            json["stroke_width"] = 1.5
        }
    }

    static func variant(of base: NamedCaptionStyle, id: UUID, name: String,
                        _ change: (inout [String: Any]) -> Void) throws -> NamedCaptionStyle {
        var named = base
        named.id = id
        named.name = name
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(named.style)) as? [String: Any] ?? [:]
        change(&json)
        named.style = try JSONDecoder().decode(CaptionStyle.self, from: JSONSerialization.data(withJSONObject: json))
        return named
    }

    /// The red-bar plate: name in condensed white capitals over a second line,
    /// a red bar down the left edge, no box.
    static func redBar(second: String, color: String, imagesDirectory: String, trailing: Bool = false) -> TagStyle {
        var name = TagLineStyle(field: "Name", font: "Bebas Neue", scale: 1, color: "#ffffff", bold: false, uppercase: true)
        name.fontOverride = "Bebas Neue"
        var line = TagLineStyle(field: second, font: "Bebas Neue", scale: 0.62, color: color, bold: false, uppercase: true)
        line.fontOverride = "Bebas Neue"
        var style = TagStyle(name: name, description: line, alignment: trailing ? "trailing" : "leading", bgOn: false, cornerRadius: 0,
                             images: [TagImage(id: UUID(uuidString: "6C1B0E52-8E3A-4F1B-9C2D-7A55C0D1E921")!,
                                               path: imagesDirectory + "/PG Red Bar.png", x: trailing ? 0.988 : 0.012, y: 0.5,
                                               width: 0.03, opacity: 1, behindText: false)])
        style.decor = TextDecor()
        style.decor?.shadowOn = true
        // Strong enough to keep the white lines readable over bright shirts and windows.
        style.decor?.shadowOpacity = 0.7
        style.decor?.shadowBlur = 0.08
        return style
    }

    static func tagStyles(imagesDirectory: String) -> [NamedTagStyle] {
        [NamedTagStyle(id: pgRedBarID, name: "PG Red Bar",
                       style: redBar(second: "Instagram", color: "#ffffff", imagesDirectory: imagesDirectory)),
         // The speaker on the right of a split or two-shot: bar on the right edge.
         NamedTagStyle(id: pgRedBarRightID, name: "PG Red Bar · Right",
                       style: redBar(second: "Instagram", color: "#ffffff", imagesDirectory: imagesDirectory, trailing: true))]
    }

    /// Overlay templates seen in the reels, as stored JSON.
    static func overlays(imagesDirectory: String) -> [String: String] {
        let logo = imagesDirectory + "/PG Logo White.png", fade = imagesDirectory + "/PG Bottom Fade.png"
        func image(_ path: String, x: Double, y: Double, w: Double) -> String {
            ##"{"path":"\##(path)","x_frac":\##(x),"y_frac":\##(y),"w_frac":\##(w),"start_time":0,"end_time":3,"unbounded":true,"opacity":1,"trans_in":"cut","trans_out":"cut"}"##
        }
        let shadow = ##""decor":{"shadowOn":true,"shadowOpacity":0.5,"shadowStyle":"soft"}"##
        // Landscape title: a condensed first name over a thin last name, left of centre.
        let title = ##"{"images":[],"texts":[{"text":"VIRNA","dynamic":true,"fontfamily":"Bebas Neue","fontsize":560,"fontcolor":"#ffffff","alignment":"left","position":"top","x_frac":0.3,"y_frac":0.26,"w_frac":0.5,"h_frac":0.24,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)},{"text":"JANDIROBA","dynamic":true,"fontfamily":"HelveticaNeue-UltraLight","fontsize":420,"fontcolor":"#ffffff","alignment":"left","position":"top","x_frac":0.3,"y_frac":0.44,"w_frac":0.5,"h_frac":0.16,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)}]}"##
        return [
            "PG Logo Top Left": ##"{"texts":[],"images":[\##(image(logo, x: 0.145, y: 0.11, w: 0.24))]}"##,
            "Fighter Files Title": title,
            // The same name title laid out for a vertical reel (1080×1920).
            "Fighter Name Title": ##"{"images":[],"texts":[{"text":"KEVIN","dynamic":true,"fontfamily":"Bebas Neue","fontsize":260,"fontcolor":"#ffffff","alignment":"left","position":"top","x_frac":0.5,"y_frac":0.36,"w_frac":0.86,"h_frac":0.17,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)},{"text":"NATIVIDAD","dynamic":true,"fontfamily":"HelveticaNeue-UltraLight","fontsize":180,"fontcolor":"#ffffff","alignment":"left","position":"top","x_frac":0.5,"y_frac":0.48,"w_frac":0.86,"h_frac":0.11,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)}]}"##,
            "PG Logo": ##"{"texts":[],"images":[\##(image(logo, x: 0.5, y: 0.855, w: 0.49))]}"##,
            "PG Logo Fade": ##"{"texts":[],"images":[\##(image(fade, x: 0.5, y: 0.85, w: 1.0)),\##(image(logo, x: 0.5, y: 0.855, w: 0.49))]}"##,
            "PG Logo Small Top": ##"{"texts":[],"images":[\##(image(logo, x: 0.5, y: 0.089, w: 0.2))]}"##,
            "Hook Headline": ##"{"images":[],"texts":[{"text":"PRATES SAYS ROUND\nHE WILL KO MAKHACHEV","dynamic":true,"fontfamily":"Bebas Neue","fontsize":104,"fontcolor":"#ffffff","alignment":"center","position":"top","x_frac":0.5,"y_frac":0.145,"w_frac":0.74,"h_frac":0.13,"start_time":0,"end_time":3,"unbounded":true,"trans_in":"cut","trans_out":"cut","box_opacity":0,\##(shadow)}]}"##,
            // The Chris Taco reel: two lines just under the seam of a guest-over-host split.
            "Seam Headline": ##"{"images":[],"texts":[{"text":"UFC CHRIS TACO HAS SOMETHING\nTO SAY ABOUT CHARLES OLIVEIRA","dynamic":true,"fontfamily":"Bebas Neue","fontsize":78,"fontcolor":"#ffffff","alignment":"center","position":"middle","x_frac":0.5,"y_frac":0.648,"w_frac":0.8,"h_frac":0.1,"start_time":0,"end_time":4.2,"unbounded":true,"trans_in":"cut","trans_out":"cut","box_opacity":0,\##(shadow)}]}"##,
            "Lesson Title": ##"{"images":[],"texts":[{"text":"ANDRÉ DIDA ENSINA\nFINTA DE QUEDA\nCOM OVERHAND","dynamic":true,"fontfamily":"Montserrat","bold":true,"fontsize":80,"fontcolor":"#ffffff","alignment":"center","position":"bottom","x_frac":0.5,"y_frac":0.73,"w_frac":0.8,"h_frac":0.15,"start_time":0,"end_time":3.5,"unbounded":false,"trans_in":"cut","trans_out":"fade","box_opacity":0,\##(shadow)}]}"##,
            "Quote Headline": ##"{"images":[],"texts":[{"text":"BOXING\nPAYS\nBETTER","dynamic":true,"fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#ffffff","alignment":"left","position":"middle","x_frac":0.49,"y_frac":0.58,"w_frac":0.8,"h_frac":0.3,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0,\##(shadow)},{"text":"\u201C","fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#E0201B","position":"middle","x_frac":0.055,"y_frac":0.47,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0},{"text":"\u201D","fontfamily":"Next Sphere","bold":true,"fontsize":150,"fontcolor":"#E0201B","position":"middle","x_frac":0.93,"y_frac":0.7,"start_time":0,"end_time":3,"unbounded":false,"trans_in":"fade","trans_out":"fade","box_opacity":0}]}"##,
        ]
    }

    /// The end card most reels close on, cut from the reels into the Bumpers library.
    static let outroCard = "PG Outro - Descubra.mp4"

    /// Templates laid out for a 16:9 frame (previewed at 1920×1080).
    static let landscapeOverlays: Set<String> = ["PG Logo Top Left", "Fighter Files Title"]

    /// The YouTube trailers' closing card, 16:9.
    static let landscapeOutroCard = "PG Outro - Watch on YouTube (16x9).mp4"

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
                   description: "Guest on top, Marcello below, white capitals on the seam, red-bar name tags, gym B-roll cut in full screen, the logo at the bottom and the Peace Grappler end card. Like @peacegrappler_podcast's Radni Barcelos, Vitor Petrino, Melissa Gatto and Vinicius Reviravolta reels.",
                   frames: [("hook", 1.7), ("words", 15), ("signature", 8.5), ("end", 23)],
                   settings: common([
                       "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .layout, layout: "Split")),
                       "captionPosition": .string("middle"), "nameTags": .bool(true),
                       "targetDurationSeconds": .number(32),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(outroCard),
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
                       "targetDurationSeconds": .number(45), "useMusic": .bool(true),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(outroCard),
                   ])),
            Source(name: "Studio Podcast · Cutaways", kind: "Podcast", shortcode: "Dd9xWPnSg6T",
                   description: "The in-studio conversation full screen, cutting to whoever talks, with rankings and fighter graphics laid over the lower half; white capitals in the middle and the logo at the bottom. Like @peacegrappler_podcast's Johnny Walker reel.",
                   frames: [("hook", 0.7), ("words", 3.5), ("signature", 5), ("end", 9.5)],
                   settings: common([
                       "formatPreset": .string("podcast"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, moves: .cuts, speakerShot: .talker)),
                       "captionPosition": .string("middle"), "nameTags": .bool(true),
                       "targetDurationSeconds": .number(12), "useMusic": .bool(true),
                   ])),
            Source(name: "Hook Title · Kinetic Captions", kind: "Interview", shortcode: "DgOf-5iBrKs",
                   description: "Opens on Marcello's question under a two-line Bebas headline at the top for its first 3 s, then the guest's answer full screen with PG Preferred captions: words build in one at a time, the key word large and glowing, red highlights. Like @peacegrappler_podcast's Prates reel.",
                   frames: [("hook", 0.8), ("words", 3), ("signature", 5.5), ("end", 11.5)],
                   settings: common([
                       // Prates holds the picture through his whole answer: no cut to the listener.
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, speakerShot: .talker,
                                                                  talkerMaxShot: TalkerShotPlanning.maxRange.upperBound)),
                       "captionStyleID": .string(pgPreferredID), "includeWatermark": .bool(false), "nameTags": .bool(false), "useBRoll": .bool(false),
                       // The question first (podcast preset), under the top headline for its 2.9 s.
                       "formatPreset": .string("podcast"),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Hook Headline"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(2.9),
                       "targetDurationSeconds": .number(13),
                   ]), alsoKinds: ["Podcast"]),
            Source(name: "Remote Interview · Hook Split", kind: "Interview", shortcode: "DgvqgQFBbZ7",
                   description: "Guest on top, Marcello below, cutting to whoever talks full screen every second or so; a two-line white headline just under the seam for the first 4 s, over the split and the B-roll alike; PG Preferred captions building word by word with red highlights just above the seam; fight and walkout B-roll full frame. Opens on Marcello's question. No name tags, logo or end card. Like @peacegrappler_podcast's Chris Taco reel.",
                   frames: [("hook", 0.6), ("words", 4.5), ("signature", 5.6), ("end", 15.5)],
                   settings: common([
                       "formatPreset": .string("podcast"),
                       "framing": RecipeStarters.framing(Framing(subject: .layout, layout: "Split", layoutBreaks: true,
                                                                 layoutBreakSplit: 1.2, layoutBreakFull: 1.2)),
                       "captionStyleID": .string(pgPreferredID), "captionPosition": .string("custom:0.5,0.47"),
                       "includeWatermark": .bool(false), "nameTags": .bool(false),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Seam Headline"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(4.2),
                       "targetDurationSeconds": .number(16),
                   ]), alsoKinds: ["Podcast"]),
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
                       "targetDurationSeconds": .number(17), "useMusic": .bool(true),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(outroCard),
                   ])),
            Source(name: "Fighter Files · Landscape Trailer", kind: "Interview", shortcode: "DSLsn69j7_W",
                   description: "A 16:9 trailer for a YouTube episode: the remote interview cross-faded with the fighter's fight footage over a music bed, the name in big condensed and thin type, thin subtitles on the bottom edge, the logo small at the top left and a Watch full episode on YouTube card to close. Like @peacegrappler_podcast's Fighter Files trailers (Virna Jandiroba, Vanilto Antunes).",
                   frames: [("hook", 0.5), ("words", 15), ("signature", 3), ("end", 59.5)],
                   settings: common([
                       "renderSettings": RecipeStarters.render(.landscape1080), "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .original)),
                       "captionStyleID": .string(pgSubtitlesLandscapeID.uuidString), "captionPosition": .string("custom:0.5,0.93"),
                       "nameTags": .bool(false), "includeHeadline": .bool(true),
                       "useMusic": .bool(true), "transitionChoice": .string("fade"),
                       "watermarkOverlayTemplate": .string("PG Logo Top Left"),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(landscapeOutroCard),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Fighter Files Title"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(3),
                       "targetDurationSeconds": .number(58),
                   ])),
            Source(name: "Fight Highlights · Slow-Mo & Flash", kind: "Fight", shortcode: "DOd4bs0gCS-",
                   description: "A fight-night recap cut to the music: the fighter's name big over the first exchange, fast cuts with a white flash or a whip-pan on every other one, slowed into the strikes that land with a flash on contact, the fight's sound muted under the track, the logo small at the top and the Peace Grappler end card. Like @peacegrappler_podcast's Carol Foro, Mackson Lee and Caio Borralho highlight reels.",
                   frames: [("hook", 7.2), ("words", 22), ("signature", 28), ("end", 38.5)],
                   settings: common([
                       "formatPreset": .string("mma-exchange"),
                       "framing": RecipeStarters.framing(Framing(subject: .vipFocus)),
                       "addCaptions": .bool(false), "includeHeadline": .bool(true), "nameTags": .bool(false), "useBRoll": .bool(false),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Fighter Name Title"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(3),
                       "strikeHighlights": .bool(true), "strikeSlowMotion": .string("medium"), "strikeFlash": .bool(true),
                       "useMusic": .bool(true), "muteSource": .bool(true),
                       "watermarkOverlayTemplate": .string("PG Logo Small Top"),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(outroCard),
                       "transitionChoice": .string(WizardPlanRules.flashWhipChoice),
                       "targetDurationSeconds": .number(32),
                   ])),
            Source(name: "Fighter Files Promo", kind: "Fight", shortcode: "DSvp8waAAT2",
                   description: "A fighter's story told over his fights, to send viewers to the full episode: the interview full screen, cut away to his knockouts and finishes, small white capitals on the middle, his name big in condensed and thin type over the opening, a music bed under his voice, flashes and whip-pans between shots, the logo small at the top and the Peace Grappler logo card to close. Like @peacegrappler_podcast's vertical Fighter Files reels (Eryk Anders, Bassil Hafez, Marcos Tailandês).",
                   frames: [("hook", 2), ("words", 3), ("signature", 6), ("end", 39)],
                   settings: common([
                       "formatPreset": .string("interview"),
                       "framing": RecipeStarters.framing(Framing(subject: .speakerFocus, speakerShot: .talker)),
                       "captionStyleID": .string(pgCapsCompactID.uuidString), "captionPosition": .string("middle"),
                       "nameTags": .bool(false), "useBRoll": .bool(true),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Fighter Name Title"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(4),
                       "useMusic": .bool(true), "muteSource": .bool(false),
                       "transitionChoice": .string(WizardPlanRules.flashWhipChoice),
                       "watermarkOverlayTemplate": .string("PG Logo Small Top"),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string("PG Outro - Siga.mp4"),
                       "targetDurationSeconds": .number(36),
                   ])),
            Source(name: "Technique Breakdown · Drawn Pauses", kind: "Fight", shortcode: "DQXYRn4gWnN",
                   description: "One exchange taken apart: slowed into contact, paused on the key moments with lines drawn over the fighters, white capitals for the explanation, a headline naming the technique, the fight's own sound, the logo at the bottom and the Peace Grappler end card. The account has no breakdowns yet; built on the fight footage of @peacegrappler_podcast's Fighter Files trailers (Eric Shelton vs Pantoja).",
                   frames: [("hook", 0.5), ("words", 7), ("signature", 18), ("end", 34)],
                   settings: common([
                       "formatPreset": .string("mma-technique"),
                       "framing": RecipeStarters.framing(Framing(subject: .vipFocus)),
                       "enableTextOverlays": .bool(true), "includeHeadline": .bool(true), "nameTags": .bool(false), "useBRoll": .bool(false),
                       "strikeHighlights": .bool(true), "strikeSlowMotion": .string("strong"), "drawnPauses": .bool(true),
                       "includeOutroBumper": .bool(true), "outroBumperLibraryPath": .string(outroCard),
                       "fixedOverlayEnabled": .bool(true), "fixedOverlayTemplate": .string("Hook Headline"),
                       "fixedOverlayStart": .number(0), "fixedOverlayDuration": .number(4),
                       "targetDurationSeconds": .number(45),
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
            var recipe = VideoRecipe(id: id, name: source.name, kind: source.kind, description: source.description,
                                     settings: VideoRecipes.recipeFields(source.settings),
                                     asks: ["targetDurationSeconds"], sourceReel: reel, createdAt: now)
            if !source.alsoKinds.isEmpty { recipe.setKinds([source.kind] + source.alsoKinds) }
            recipes.append(recipe)
        }

        // Replace every recipe; the starter set stays marked as seeded so
        // the deleted starters are not added back.
        profile.videoRecipes = VideoRecipes.sorted(recipes)
        profile.startersVersion = max(profile.startersVersion ?? 0, RecipeStarters.version)
        // Caption looks: the ones the reels use, plus the profile's other PG
        // looks; everything else goes.
        let added = [try Self.pgCaps(), try Self.pgSubtitles(), try Self.pgCapsRed(), try Self.pgCapsCompact(),
                     try Self.pgSubtitlesLandscape()]
        let addedIDs = Set(added.map(\.id))
        profile.captionStyles = (profile.captionStyles ?? []).filter { !addedIDs.contains($0.id) && $0.name.hasPrefix("PG") } + added
        // A person whose own caption look is gone falls back to the reel's.
        let kept = Set((profile.captionStyles ?? []).map(\.id.uuidString))
        profile.personCaptionStyles = profile.personCaptionStyles?.filter { kept.contains($0.value) }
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
            // Each text on a full frame (1080×1920, or 1920×1080 for the landscape ones).
            if let preview {
                try FileManager.default.createDirectory(at: preview, withIntermediateDirectories: true)
                let wide = Self.landscapeOverlays.contains(name)
                let renderer = TextOverlayRenderer(videoWidth: wide ? 1920 : 1080, videoHeight: wide ? 1080 : 1920, safeArea: nil)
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
