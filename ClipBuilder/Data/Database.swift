import Foundation
import CryptoKit
import Synchronization

// MAP — Database is split by table group. This file keeps the schema,
// migrations, and shared helpers. Queries live in extensions:
//
//   Database+ScriptState.swift   Library state for Builder scripts (outside timeline snapshots)
//   Database+Projects.swift      projects, project timelines
//   Database+Videos.swift        videos, video notes, fight outcomes, person markers, video people,
//                                taste studies, Center Stage hints, voice profiles
//   Database+Analysis.swift      scenes, analysis checkpoints, analysis runs
//   Database+People.swift        people
//   Database+TagFields.swift     cached person tag descriptions
//   Database+Transcripts.swift   transcripts, speaker attribution
//   Database+WizardSelections.swift selections and their saved takes
//   Database+TranscriptPicks.swift  Express transcript picks and their saved selections
//   Database+WizardHighlights.swift highlight history, Express Q&A picks
//   Database+Generated.swift     generated videos, reviews, preferences, lessons, wizard research
//   Database+Fights.swift        fight events, fight research
//   Database+FightMoments.swift  Fight Moments (local only, not synced)
//   Database+Instagram.swift     Instagram accounts, media, reports
//
// The trailing extensions in this file cover Google Drive media and output roles.

/// One `Database` per brand profile, mirroring db.py: same file layout
/// (`<data>/profiles_db/<Profile>.db`), same schema, same lazy column
/// migrations — so databases created by the Python app open unchanged.
actor Database {
    let connection: SQLiteConnection
    let path: URL
    /// Set first when the library is about to be replaced or deleted.
    nonisolated private let letGo = Mutex((isLetGo: false, saving: 0))
    /// Work still holding this library must end, and never take what is
    /// missing for something to buy again.
    nonisolated var isLetGo: Bool { letGo.withLock { $0.isLetGo } }
    nonisolated func markLetGo() { letGo.withLock { $0.isLetGo = true } }
    /// Ends the work of a library let go of, as Stop would.
    nonisolated func checkKept() throws { if isLetGo { throw CancellationError() } }
    /// Files and rows written together, or an answer being paid for: starts
    /// only in a library still kept, which then closes after `endSaving`.
    nonisolated func beginSaving() throws {
        try letGo.withLock {
            guard !$0.isLetGo else { throw CancellationError() }
            $0.saving += 1
        }
    }
    nonisolated func endSaving() { letGo.withLock { $0.saving -= 1 } }
    /// Waits for what is being saved, but not for good.
    nonisolated func saved(within limit: Duration = .seconds(60)) async {
        let end = ContinuousClock.now + limit
        while letGo.withLock({ $0.saving > 0 }), // A stopped wait would only spin.
              .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
    let creationDates: VideoCreationDates
    var createdDatesBackfilled = false
    /// The scene ids found in each saved plan and document, with the text they
    /// were found in: a refresh parses only what changed since the last one.
    var parsedSceneReferences: [SceneReferenceSource: (json: String, ids: Set<Int64>)] = [:]

    static let schema = """
    CREATE TABLE IF NOT EXISTS videos (
        id INTEGER PRIMARY KEY,
        hash TEXT UNIQUE NOT NULL,
        filename TEXT NOT NULL,
        path TEXT NOT NULL,
        duration REAL DEFAULT 0,
        width INTEGER DEFAULT 0,
        height INTEGER DEFAULT 0,
        wide BOOLEAN DEFAULT 0,
        discovered_at TEXT DEFAULT (datetime('now')),
        analyzed_at TEXT,
        podcast_layout TEXT,
        podcast_seam_x REAL,
        podcast_layout_confidence REAL,
        podcast_tiles_json TEXT
    );

    CREATE TABLE IF NOT EXISTS builder_prerequisites (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        signature TEXT NOT NULL,
        outcome_json TEXT NOT NULL,
        PRIMARY KEY (video_id, kind)
    );

    CREATE TABLE IF NOT EXISTS analysis_runs (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        instructions TEXT NOT NULL DEFAULT '',
        provider TEXT,
        model TEXT,
        has_transcript INTEGER DEFAULT 0,
        sample_interval REAL DEFAULT 0,
        notes_json TEXT,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_analysis_runs_video ON analysis_runs(video_id);

    CREATE TABLE IF NOT EXISTS scenes (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        run_id INTEGER REFERENCES analysis_runs(id) ON DELETE CASCADE,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        excluded BOOLEAN DEFAULT 0,
        ignored BOOLEAN DEFAULT 0,
        favorite INTEGER DEFAULT 0,
        favorite_provider TEXT,
        favorite_model TEXT,
        crop_x_frac REAL,
        free_crops TEXT,
        center_stage_path TEXT,
        curated INTEGER DEFAULT 0,
        edit_start REAL,
        edit_end REAL,
        narrative TEXT,
        score REAL,
        excitement REAL,
        parent_scene_id INTEGER REFERENCES scenes(id) ON DELETE SET NULL,
        UNIQUE(video_id, run_id, start_time, end_time)
    );

    CREATE TABLE IF NOT EXISTS scene_tags (
        scene_id INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
        tag TEXT NOT NULL,
        PRIMARY KEY (scene_id, tag)
    );

    CREATE TABLE IF NOT EXISTS transcript_picks (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        original_start REAL NOT NULL,
        original_end REAL NOT NULL,
        scene_id INTEGER REFERENCES scenes(id) ON DELETE SET NULL,
        created_at TEXT DEFAULT (datetime('now')),
        project_id INTEGER REFERENCES projects(id) ON DELETE CASCADE,
        kept INTEGER NOT NULL DEFAULT 1,
        -- The transcript set the pick was made on; synced. NULL (a pick from
        -- before schema 51) shows under every set.
        transcription_key TEXT,
        -- Picks added together as one unit (several passages played back to
        -- back) share a key and sit next to each other in `position` order;
        -- synced. NULL is a pick on its own.
        group_key TEXT
    );

    -- A name the user gave a transcript set. Local, not synced.
    CREATE TABLE IF NOT EXISTS transcription_set_names (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        transcription_key TEXT NOT NULL,
        name TEXT NOT NULL,
        PRIMARY KEY (video_id, transcription_key)
    );

    CREATE TABLE IF NOT EXISTS fight_picks (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        original_start REAL NOT NULL,
        original_end REAL NOT NULL,
        event_ids TEXT NOT NULL DEFAULT '[]',
        scene_id INTEGER REFERENCES scenes(id) ON DELETE SET NULL,
        created_at TEXT DEFAULT (datetime('now')),
        project_id INTEGER REFERENCES projects(id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS fight_moments (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        rank INTEGER NOT NULL,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        score REAL NOT NULL,
        kind TEXT NOT NULL DEFAULT 'other',
        title TEXT NOT NULL DEFAULT '',
        reason TEXT NOT NULL DEFAULT '',
        action_signal REAL NOT NULL DEFAULT 0,
        crowd_signal REAL NOT NULL DEFAULT 0,
        commentary_signal REAL NOT NULL DEFAULT 0,
        event_ids TEXT NOT NULL DEFAULT '[]',
        judged INTEGER NOT NULL DEFAULT 0,
        provider TEXT,
        model TEXT,
        actions_key TEXT,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_fight_moments_video ON fight_moments(video_id, rank);

    -- Passages Nano's AI found per mood, for one transcription and about one
    -- reel length (NanoSavedPicks). Local, not in Team Sync.
    CREATE TABLE IF NOT EXISTS nano_passage_picks (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        mood TEXT NOT NULL,
        target REAL NOT NULL,
        transcript TEXT NOT NULL,
        passages TEXT NOT NULL DEFAULT '[]',
        created_at TEXT DEFAULT (datetime('now')),
        UNIQUE (video_id, mood, target)
    );

    CREATE TABLE IF NOT EXISTS moments (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        note TEXT,
        dialog TEXT
    );

    CREATE TABLE IF NOT EXISTS video_notes (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        note TEXT NOT NULL,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_video_notes_video ON video_notes(video_id);

    CREATE TABLE IF NOT EXISTS fight_outcomes (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        run_id INTEGER NOT NULL REFERENCES analysis_runs(id) ON DELETE CASCADE,
        method TEXT NOT NULL,
        winner_key TEXT,
        loser_key TEXT,
        event TEXT,
        round INTEGER,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_fight_outcomes_video ON fight_outcomes(video_id);

    CREATE TABLE IF NOT EXISTS person_markers (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        x REAL NOT NULL,
        y REAL NOT NULL,
        width REAL NOT NULL,
        height REAL NOT NULL,
        person_id INTEGER REFERENCES people(id) ON DELETE SET NULL,
        ignored INTEGER DEFAULT 0,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_person_markers_video ON person_markers(video_id);

    CREATE TABLE IF NOT EXISTS transcript_backups (
        video_id INTEGER PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
        json TEXT NOT NULL,
        created_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS analysis_checkpoints (
        video_id INTEGER PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
        json TEXT NOT NULL,
        updated_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS voice_profiles (
        person_key TEXT NOT NULL,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        vector_json TEXT NOT NULL,
        windows INTEGER NOT NULL,
        correction_windows INTEGER NOT NULL DEFAULT 0,
        updated_at TEXT DEFAULT (datetime('now')),
        PRIMARY KEY (person_key, video_id)
    );

    CREATE TABLE IF NOT EXISTS video_people (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        person_id INTEGER NOT NULL REFERENCES people(id) ON DELETE CASCADE,
        portrait_at REAL NOT NULL DEFAULT 0,
        portrait_json TEXT,
        ranges_json TEXT,
        detected_at TEXT DEFAULT (datetime('now')),
        vip INTEGER,
        vip_source TEXT,
        PRIMARY KEY (video_id, person_id)
    );

    CREATE TABLE IF NOT EXISTS taste_studies (
        media_id INTEGER PRIMARY KEY,
        category_key TEXT,
        studied_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS center_stage_hints (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        x REAL NOT NULL,
        y REAL NOT NULL,
        width REAL NOT NULL,
        height REAL NOT NULL,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_center_stage_hints_video ON center_stage_hints(video_id);

    CREATE TABLE IF NOT EXISTS video_subjects (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        color_index INTEGER NOT NULL DEFAULT 0,
        rects_json TEXT NOT NULL DEFAULT '[]',
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_video_subjects_video ON video_subjects(video_id);

    CREATE TABLE IF NOT EXISTS people (
        id INTEGER PRIMARY KEY,
        key TEXT UNIQUE NOT NULL,
        name TEXT NOT NULL DEFAULT '',
        descriptor TEXT NOT NULL DEFAULT '',
        created_at TEXT DEFAULT (datetime('now')),
        category TEXT
    );

    CREATE TABLE IF NOT EXISTS analyzed_tags (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        tag TEXT NOT NULL,
        analyzed_at TEXT DEFAULT (datetime('now')),
        PRIMARY KEY (video_id, tag)
    );

    CREATE TABLE IF NOT EXISTS grades (
        id INTEGER PRIMARY KEY,
        scene_id INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
        score INTEGER NOT NULL,
        graded_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS wizard_selections (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        recipe TEXT NOT NULL,
        step1_options_json TEXT NOT NULL,
        best_take_id INTEGER REFERENCES wizard_selection_takes(id) ON DELETE SET NULL,
        created_at TEXT DEFAULT (datetime('now')),
        edited_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_wizard_selections_project ON wizard_selections(project_id);

    CREATE TABLE IF NOT EXISTS wizard_selection_takes (
        id INTEGER PRIMARY KEY,
        selection_id INTEGER NOT NULL REFERENCES wizard_selections(id) ON DELETE CASCADE,
        ordinal INTEGER NOT NULL,
        note TEXT,
        plan_json TEXT NOT NULL,
        scene_ids_json TEXT NOT NULL,
        proxy_path TEXT,
        critic_score INTEGER,
        critic_notes TEXT,
        provenance_json TEXT,
        created_at TEXT DEFAULT (datetime('now')),
        UNIQUE(selection_id, ordinal)
    );

    CREATE TABLE IF NOT EXISTS generated_videos (
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL,
        duration REAL DEFAULT 0,
        timeline_json TEXT NOT NULL,
        caption TEXT DEFAULT '',
        generated_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS projects (
        id INTEGER PRIMARY KEY,
        profile_name TEXT NOT NULL,
        name TEXT NOT NULL,
        created_at TEXT DEFAULT (datetime('now')),
        last_opened_at TEXT DEFAULT (datetime('now')),
        archived INTEGER DEFAULT 0,
        is_home INTEGER NOT NULL DEFAULT 0,
        thumbnail_video_id INTEGER REFERENCES videos(id) ON DELETE SET NULL,
        ui_state_json TEXT,
        languages_json TEXT
    );
    CREATE TABLE IF NOT EXISTS project_videos (
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        PRIMARY KEY (project_id, video_id)
    );
    CREATE INDEX IF NOT EXISTS idx_project_videos_video ON project_videos(video_id);

    -- Highlight history (docs/Highlight-History-Plan.md): one row per
    -- generated take or rendered reel. Footage is identified by video hash
    -- and source time in footage_json; plan_json keeps this Mac's scene ids.
    CREATE TABLE IF NOT EXISTS wizard_highlights (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        flow TEXT NOT NULL,
        batch_id TEXT,
        parent_id INTEGER REFERENCES wizard_highlights(id) ON DELETE SET NULL,
        selection_id INTEGER REFERENCES wizard_selections(id) ON DELETE SET NULL,
        take_id INTEGER REFERENCES wizard_selection_takes(id) ON DELETE SET NULL,
        generated_video_id INTEGER REFERENCES generated_videos(id) ON DELETE SET NULL,
        video_hashes_json TEXT NOT NULL DEFAULT '[]',
        footage_json TEXT NOT NULL DEFAULT '[]',
        settings_json TEXT NOT NULL DEFAULT '{}',
        plan_json TEXT,
        provenance_json TEXT,
        note TEXT,
        author TEXT,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_wizard_highlights_project ON wizard_highlights(project_id, created_at);

    -- Express Q&A kept exchanges, one set per source video per project.
    CREATE TABLE IF NOT EXISTS qa_picks (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        scene_id INTEGER NOT NULL REFERENCES scenes(id) ON DELETE CASCADE,
        position INTEGER NOT NULL DEFAULT 0,
        created_at TEXT DEFAULT (datetime('now')),
        UNIQUE(project_id, video_id, scene_id)
    );

    -- Express reel: the items selected across the Footage sections, in reel
    -- order, per source video per project (docs/Express-Reel-List-Plan.md).
    CREATE TABLE IF NOT EXISTS express_reel_items (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        item_id INTEGER NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        scene_id INTEGER,
        start_time REAL NOT NULL DEFAULT 0,
        end_time REAL NOT NULL DEFAULT 0,
        title TEXT NOT NULL DEFAULT '',
        created_at TEXT DEFAULT (datetime('now')),
        UNIQUE(project_id, video_id, kind, item_id)
    );

    -- The AI Wizard's Nano tab: the reel being put together, per source
    -- video per project (docs/Nano-Wizard-Plan.md). Never synced.
    CREATE TABLE IF NOT EXISTS neo_reels (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        clips_json TEXT NOT NULL DEFAULT '[]',
        updated_at TEXT DEFAULT (datetime('now')),
        UNIQUE(project_id, video_id)
    );

    -- Faces seen in a source video over time, for text to keep clear of
    -- (docs/Text-Avoidance-Plan.md). A cache of this Mac's own measurement,
    -- keyed to the file's fingerprint; never synced.
    CREATE TABLE IF NOT EXISTS source_faces (
        video_id INTEGER PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
        fingerprint TEXT NOT NULL,
        version INTEGER NOT NULL,
        track_json TEXT NOT NULL,
        updated_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS timelines (
        id INTEGER PRIMARY KEY,
        project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        kind TEXT NOT NULL DEFAULT 'builder',
        document_json TEXT NOT NULL DEFAULT '{}',
        created_at TEXT DEFAULT (datetime('now')),
        edited_at TEXT DEFAULT (datetime('now')),
        source_run_id TEXT,
        thumbnail_video_id INTEGER REFERENCES videos(id) ON DELETE SET NULL,
        view_state_json TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_timelines_project ON timelines(project_id, edited_at DESC);

    CREATE TABLE IF NOT EXISTS wizard_research (
        id INTEGER PRIMARY KEY,
        topic TEXT NOT NULL,
        result_json TEXT NOT NULL,
        researched_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS fight_research (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL UNIQUE REFERENCES videos(id) ON DELETE CASCADE,
        fight_label TEXT NOT NULL DEFAULT '',
        event TEXT NOT NULL DEFAULT '',
        fight_date TEXT NOT NULL DEFAULT '',
        summary_json TEXT NOT NULL DEFAULT '{}',
        sources_json TEXT NOT NULL DEFAULT '[]',
        provider TEXT,
        model TEXT,
        researched_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS fight_event_generations (
        video_id INTEGER PRIMARY KEY REFERENCES videos(id) ON DELETE CASCADE,
        generation INTEGER NOT NULL
    );
    -- Where each scored strike's limb and impact are in the picture
    -- (StrikeHighlightRules.Track as JSON; NULL when none was found).
    -- Derived from the file and fight_events, so it stays on this Mac.
    CREATE TABLE IF NOT EXISTS strike_highlights (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        fighter_key TEXT NOT NULL DEFAULT '',
        contact_time REAL,
        track_json TEXT,
        rules_version INTEGER NOT NULL DEFAULT 1,
        -- The fight_event_generations value of the events it describes.
        generation INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY(video_id, at_time, fighter_key)
    );
    CREATE TABLE IF NOT EXISTS analysis_passes (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        pass TEXT NOT NULL,
        version INTEGER NOT NULL,
        status TEXT NOT NULL CHECK(status IN ('running', 'completed', 'cancelled', 'failed')),
        started_at TEXT NOT NULL,
        completed_at TEXT,
        note TEXT,
        PRIMARY KEY(video_id, pass, started_at)
    );
    -- Reviewer decisions stay local; corrected event rows keep their existing sync identity.
    CREATE TABLE IF NOT EXISTS fight_corrections (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        at_time REAL NOT NULL,
        fighter_key TEXT NOT NULL,
        action TEXT NOT NULL,
        detail TEXT,
        new_time REAL, new_fighter_key TEXT, new_action TEXT, new_detail TEXT,
        new_end_time REAL, new_outcome TEXT, new_target_key TEXT,
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_fight_corrections_video ON fight_corrections(video_id);
    -- Local review learning; deliberately absent from SyncTable.
    CREATE TABLE IF NOT EXISTS fight_scoring_lessons (
        id INTEGER PRIMARY KEY, text TEXT NOT NULL, source_count INTEGER NOT NULL,
        created_at TEXT DEFAULT (datetime('now')), enabled INTEGER NOT NULL DEFAULT 1
    );
    CREATE TABLE IF NOT EXISTS fight_correction_learning (
        correction_id INTEGER PRIMARY KEY REFERENCES fight_corrections(id) ON DELETE CASCADE,
        fingerprint TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS fight_scoring_learning_state (
        id INTEGER PRIMARY KEY CHECK(id = 1), revision INTEGER NOT NULL DEFAULT 0,
        source_count INTEGER NOT NULL DEFAULT 0
    );
    INSERT OR IGNORE INTO fight_scoring_learning_state(id) VALUES (1);
    -- The plan's correction columns do not preserve original attempt metadata or
    -- provenance. Keep a full undo snapshot and generation-checked row binding locally.
    CREATE TABLE IF NOT EXISTS fight_correction_originals (
        correction_id INTEGER PRIMARY KEY REFERENCES fight_corrections(id) ON DELETE CASCADE,
        original_json TEXT, event_id INTEGER, generation INTEGER, siblings_json TEXT, added_siblings_json TEXT
    );

    CREATE TABLE IF NOT EXISTS fight_events (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        at_time REAL NOT NULL,
        fighter_key TEXT NOT NULL DEFAULT '',
        action TEXT NOT NULL,
        points REAL NOT NULL DEFAULT 1,
        target_key TEXT,
        end_time REAL,
        outcome TEXT,
        detail TEXT,
        scoring_version INTEGER,
        generation INTEGER
    );

    CREATE TABLE IF NOT EXISTS wizard_feedback (
        id INTEGER PRIMARY KEY,
        generated_video_id INTEGER NOT NULL REFERENCES generated_videos(id) ON DELETE CASCADE,
        feedback TEXT NOT NULL,
        created_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS text_overlay_presets (
        id INTEGER PRIMARY KEY,
        name TEXT,
        data_json TEXT NOT NULL,
        thumbnail BLOB,
        created_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS transcripts (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        language TEXT NOT NULL DEFAULT '',
        is_translation BOOLEAN DEFAULT 0,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        text TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_transcripts_video_time
        ON transcripts(video_id, start_time, end_time);
    CREATE INDEX IF NOT EXISTS idx_transcripts_text
        ON transcripts(video_id, language);

    -- One language of one transcript set marked reviewed while its text
    -- hashed to content_hash (TranscriptReview.hash). The spoken language
    -- is keyed by is_translation = 0; a NULL set is stored as ''. Shared
    -- with the team. See Database+TranscriptReviews.
    CREATE TABLE IF NOT EXISTS transcript_reviews (
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        transcription_key TEXT NOT NULL,
        language TEXT NOT NULL,
        is_translation INTEGER NOT NULL DEFAULT 0,
        content_hash TEXT NOT NULL,
        reviewed_at REAL NOT NULL,
        reviewed_by TEXT,
        PRIMARY KEY (video_id, transcription_key, language, is_translation)
    );

    CREATE TABLE IF NOT EXISTS speaker_turns (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        cluster INTEGER NOT NULL,
        confidence REAL NOT NULL DEFAULT 0,
        picture_side TEXT,
        picture_confidence REAL NOT NULL DEFAULT 0,
        resolved_side TEXT,
        person_key TEXT,
        tile INTEGER
    );
    CREATE INDEX IF NOT EXISTS idx_speaker_turns_video_time
        ON speaker_turns(video_id, start_time, end_time);

    CREATE TABLE IF NOT EXISTS gaze_spans (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        tile INTEGER NOT NULL DEFAULT 0,
        person_key TEXT,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        kind TEXT NOT NULL,
        meter_version INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_gaze_spans_video_time
        ON gaze_spans(video_id, start_time);

    CREATE TABLE IF NOT EXISTS technique_analyses (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        analysis_key TEXT NOT NULL,
        range_start REAL,
        range_end REAL,
        depth TEXT NOT NULL,
        focus_key TEXT,
        review_json TEXT NOT NULL,
        provider TEXT,
        model TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_technique_analyses_video
        ON technique_analyses(video_id, created_at);

    -- A user's fix to who is who in fight footage: at at_time, the person
    -- whose box holds (x, y) (0...1, top-left) is person_key, the portable
    -- people.key. Shared with the team; see FighterTracks.Fix.
    CREATE TABLE IF NOT EXISTS fighter_bindings (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        binding_key TEXT NOT NULL,
        at_time REAL NOT NULL,
        x REAL NOT NULL,
        y REAL NOT NULL,
        person_key TEXT NOT NULL,
        created_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_fighter_bindings_video
        ON fighter_bindings(video_id, at_time);

    CREATE TABLE IF NOT EXISTS transcript_features (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        text TEXT NOT NULL DEFAULT '',
        speaker_key TEXT,
        energy REAL NOT NULL DEFAULT 0,
        kind TEXT NOT NULL DEFAULT 'speech'
    );
    CREATE INDEX IF NOT EXISTS idx_transcript_features_video_time
        ON transcript_features(video_id, start_time, end_time);

    CREATE TABLE IF NOT EXISTS topic_ranges (
        id INTEGER PRIMARY KEY,
        video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        summary TEXT NOT NULL DEFAULT '',
        speaker_keys_json TEXT NOT NULL DEFAULT '[]'
    );
    CREATE INDEX IF NOT EXISTS idx_topic_ranges_video ON topic_ranges(video_id, start_time);

    CREATE TABLE IF NOT EXISTS edit_proposals (
        id INTEGER PRIMARY KEY,
        video_id INTEGER REFERENCES videos(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        start_time REAL NOT NULL,
        end_time REAL NOT NULL,
        reason TEXT NOT NULL DEFAULT '',
        decision TEXT NOT NULL DEFAULT 'pending',
        created_at TEXT DEFAULT (datetime('now'))
    );
    CREATE INDEX IF NOT EXISTS idx_edit_proposals_video ON edit_proposals(video_id, start_time);

    CREATE TABLE IF NOT EXISTS library_asset_metadata (
        path TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        is_broll INTEGER NOT NULL DEFAULT 0,
        subjects_json TEXT NOT NULL DEFAULT '[]',
        tags_json TEXT NOT NULL DEFAULT '[]',
        provider TEXT,
        model TEXT,
        analyzed_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS reel_traits (
        video_kind TEXT NOT NULL,
        video_id TEXT NOT NULL,
        version INTEGER NOT NULL,
        traits_json TEXT NOT NULL,
        computed_at TEXT NOT NULL,
        reference INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (video_kind, video_id)
    );
    CREATE TABLE IF NOT EXISTS reel_outcomes (
        video_id TEXT PRIMARY KEY,
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        traits_version INTEGER NOT NULL,
        outcome_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS generated_video_traits (
        generated_video_id INTEGER PRIMARY KEY REFERENCES generated_videos(id) ON DELETE CASCADE,
        output_width INTEGER NOT NULL,
        output_height INTEGER NOT NULL,
        cut_cadence REAL NOT NULL,
        pace_curve TEXT NOT NULL,
        hook_type TEXT NOT NULL,
        hook_length REAL NOT NULL,
        people_json TEXT NOT NULL,
        screen_seconds_json TEXT NOT NULL,
        cut_targets_json TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS imported_externals (
        platform     TEXT NOT NULL,
        external_id  TEXT NOT NULL,
        title        TEXT,
        page_url     TEXT,
        local_path   TEXT,
        video_id     INTEGER REFERENCES videos(id) ON DELETE SET NULL,
        imported_at  TEXT DEFAULT (datetime('now')),
        PRIMARY KEY (platform, external_id)
    );

    CREATE INDEX IF NOT EXISTS idx_grades_scene ON grades(scene_id);
    CREATE INDEX IF NOT EXISTS idx_scene_tags_tag ON scene_tags(tag);
    CREATE INDEX IF NOT EXISTS idx_fight_events_video ON fight_events(video_id);
    CREATE INDEX IF NOT EXISTS idx_person_markers_person ON person_markers(person_id);
    CREATE INDEX IF NOT EXISTS idx_moments_video ON moments(video_id);
    CREATE INDEX IF NOT EXISTS idx_wizard_feedback_video ON wizard_feedback(generated_video_id);
    CREATE INDEX IF NOT EXISTS idx_wizard_research_topic ON wizard_research(topic, researched_at);

    CREATE TABLE IF NOT EXISTS ig_accounts (
        id INTEGER PRIMARY KEY,
        username TEXT UNIQUE NOT NULL COLLATE NOCASE,
        kind TEXT NOT NULL DEFAULT 'public',
        display_name TEXT,
        ig_user_id TEXT,
        followers INTEGER,
        profile_pic_path TEXT,
        last_fetched_at TEXT,
        added_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS ig_media (
        id INTEGER PRIMARY KEY,
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        media_id TEXT NOT NULL,
        media_type TEXT NOT NULL DEFAULT 'reel',
        caption TEXT DEFAULT '',
        permalink TEXT,
        posted_at TEXT,
        duration REAL DEFAULT 0,
        thumbnail_path TEXT,
        local_video_path TEXT,
        stats_json TEXT DEFAULT '{}',
        source TEXT NOT NULL DEFAULT 'ytdlp',
        fetched_at TEXT DEFAULT (datetime('now')),
        UNIQUE(account_id, media_id)
    );
    CREATE INDEX IF NOT EXISTS idx_ig_media_account ON ig_media(account_id, posted_at);

    CREATE TABLE IF NOT EXISTS generation_reviews (
        id INTEGER PRIMARY KEY,
        generated_video_id INTEGER NOT NULL UNIQUE REFERENCES generated_videos(id) ON DELETE CASCADE,
        verdict INTEGER NOT NULL DEFAULT 0,
        dimensions_json TEXT NOT NULL DEFAULT '{}',
        note TEXT NOT NULL DEFAULT '',
        created_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS clip_reviews (
        id INTEGER PRIMARY KEY,
        generated_video_id INTEGER NOT NULL REFERENCES generated_videos(id) ON DELETE CASCADE,
        clip_index INTEGER NOT NULL,
        scene_id INTEGER,
        verdict INTEGER NOT NULL,
        reasons_json TEXT NOT NULL DEFAULT '[]',
        UNIQUE(generated_video_id, clip_index)
    );

    CREATE TABLE IF NOT EXISTS wizard_preferences (
        id INTEGER PRIMARY KEY,
        chosen_video_id INTEGER REFERENCES generated_videos(id) ON DELETE SET NULL,
        rejected_video_id INTEGER REFERENCES generated_videos(id) ON DELETE SET NULL,
        chosen_rationale TEXT NOT NULL DEFAULT '',
        rejected_rationale TEXT NOT NULL DEFAULT '',
        created_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS wizard_lessons (
        id INTEGER PRIMARY KEY,
        text TEXT NOT NULL,
        pinned INTEGER NOT NULL DEFAULT 0,
        evidence TEXT NOT NULL DEFAULT '',
        created_at TEXT DEFAULT (datetime('now')),
        updated_at TEXT DEFAULT (datetime('now'))
    );

    CREATE TABLE IF NOT EXISTS ig_templates (
        id INTEGER PRIMARY KEY,
        media_id INTEGER NOT NULL UNIQUE REFERENCES ig_media(id) ON DELETE CASCADE,
        template_json TEXT NOT NULL,
        provider TEXT,
        model TEXT,
        analyzed_at TEXT DEFAULT (datetime('now'))
    );

    -- Instagram reports: history and account-level data behind the Reports
    -- tab. Every table carries `source` ('graph' = live refresh, 'import' =
    -- backfilled from the peace-grappler report artifacts); live rows always
    -- win over imported rows on the same natural key.
    CREATE TABLE IF NOT EXISTS ig_account_snapshots (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        snapshot_date TEXT NOT NULL,
        followers_count INTEGER,
        follows_count INTEGER,
        media_count INTEGER,
        source TEXT NOT NULL DEFAULT 'graph',
        PRIMARY KEY (account_id, snapshot_date)
    );

    CREATE TABLE IF NOT EXISTS ig_ai_reports (
        id TEXT PRIMARY KEY,
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        period_key TEXT NOT NULL,
        prompt TEXT NOT NULL,
        markdown TEXT NOT NULL,
        provider TEXT NOT NULL,
        model TEXT,
        created_at TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_ig_ai_reports_account ON ig_ai_reports(account_id, created_at);

    CREATE TABLE IF NOT EXISTS ig_report_media (
        id INTEGER PRIMARY KEY,
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        media_id TEXT,
        shortcode TEXT NOT NULL,
        media_type TEXT,
        media_product_type TEXT,
        caption TEXT DEFAULT '',
        caption_truncated INTEGER NOT NULL DEFAULT 0,
        permalink TEXT,
        posted_at TEXT,
        like_count INTEGER,
        comments_count INTEGER,
        thumbnail_url TEXT,
        thumbnail_path TEXT,
        source TEXT NOT NULL DEFAULT 'graph',
        fetched_at TEXT,
        UNIQUE(account_id, shortcode)
    );
    CREATE INDEX IF NOT EXISTS idx_ig_report_media_posted ON ig_report_media(account_id, posted_at);

    CREATE TABLE IF NOT EXISTS ig_media_insight_snapshots (
        id INTEGER PRIMARY KEY,
        report_media_id INTEGER NOT NULL REFERENCES ig_report_media(id) ON DELETE CASCADE,
        metric TEXT NOT NULL,
        value REAL NOT NULL,
        fetched_at TEXT NOT NULL,
        source TEXT NOT NULL DEFAULT 'graph',
        UNIQUE(report_media_id, metric, fetched_at)
    );

    CREATE TABLE IF NOT EXISTS ig_account_insights (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        metric TEXT NOT NULL,
        period TEXT NOT NULL,
        breakdown_dimension TEXT NOT NULL DEFAULT '',
        breakdown_value TEXT NOT NULL DEFAULT '',
        value REAL NOT NULL,
        end_time TEXT NOT NULL,
        source TEXT NOT NULL DEFAULT 'graph',
        PRIMARY KEY (account_id, metric, period, breakdown_dimension, breakdown_value, end_time)
    );

    CREATE TABLE IF NOT EXISTS ig_audience_demographics (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        metric TEXT NOT NULL,
        dimension TEXT NOT NULL,
        dimension_value TEXT NOT NULL,
        timeframe TEXT NOT NULL,
        value INTEGER NOT NULL,
        fetched_date TEXT NOT NULL,
        source TEXT NOT NULL DEFAULT 'graph',
        PRIMARY KEY (account_id, metric, dimension, dimension_value, timeframe, fetched_date)
    );

    CREATE TABLE IF NOT EXISTS ig_comments (
        id TEXT PRIMARY KEY,
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        report_media_id INTEGER NOT NULL REFERENCES ig_report_media(id) ON DELETE CASCADE,
        parent_comment_id TEXT,
        username TEXT,
        from_id TEXT,
        text TEXT,
        like_count INTEGER DEFAULT 0,
        hidden INTEGER DEFAULT 0,
        timestamp TEXT NOT NULL,
        ref_timestamp TEXT,
        fetched_at TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_ig_comments_account_ts ON ig_comments(account_id, timestamp);

    CREATE TABLE IF NOT EXISTS ig_commenter_rankings_import (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        period_key TEXT NOT NULL,
        as_of TEXT NOT NULL,
        username TEXT NOT NULL COLLATE NOCASE,
        rank INTEGER,
        score INTEGER,
        early INTEGER,
        text_comments INTEGER,
        emoji_comments INTEGER,
        text_replies INTEGER,
        emoji_replies INTEGER,
        total INTEGER,
        PRIMARY KEY (account_id, period_key, username)
    );

    CREATE TABLE IF NOT EXISTS ig_commenter_activity_import (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        period_key TEXT NOT NULL,
        as_of TEXT NOT NULL,
        username TEXT NOT NULL COLLATE NOCASE,
        comments INTEGER,
        replies INTEGER,
        total INTEGER,
        top_posts_json TEXT,
        PRIMARY KEY (account_id, period_key, username)
    );

    CREATE TABLE IF NOT EXISTS ig_comment_heatmap_import (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        window_end TEXT NOT NULL,
        dow INTEGER NOT NULL,
        hour INTEGER NOT NULL,
        count INTEGER NOT NULL,
        PRIMARY KEY (account_id, window_end, dow, hour)
    );

    CREATE TABLE IF NOT EXISTS ig_reel_analysis_import (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        report_media_id INTEGER NOT NULL REFERENCES ig_report_media(id) ON DELETE CASCADE,
        analysis_date TEXT NOT NULL,
        score INTEGER,
        tier TEXT,
        good_json TEXT,
        bad_json TEXT,
        top_tip TEXT,
        PRIMARY KEY (account_id, report_media_id, analysis_date)
    );

    CREATE TABLE IF NOT EXISTS ig_ignored_accounts (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        username TEXT NOT NULL COLLATE NOCASE,
        reason TEXT,
        PRIMARY KEY (account_id, username)
    );

    CREATE TABLE IF NOT EXISTS ig_report_sync_state (
        account_id INTEGER NOT NULL REFERENCES ig_accounts(id) ON DELETE CASCADE,
        key TEXT NOT NULL,
        value TEXT NOT NULL,
        PRIMARY KEY (account_id, key)
    );
    """

    /// `backupFolder` receives a copy of the library before a schema upgrade;
    /// by default `db-backups` beside `profiles_db`.
    init(path: URL, creationDates: VideoCreationDates = VideoCreationDates(),
         backupFolder: URL? = nil) throws {
        self.creationDates = creationDates
        self.path = path
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        connection = try SQLiteConnection(path: path.path)
        // Another connection can hold the lock for a moment: the Wizard's
        // synchronous one, or another copy of the app on this library. Reads
        // and writes wait for it instead of failing at once. Set as this
        // initializer ends, not here: the app opens its library on the main
        // actor, and opening must fail at once rather than freeze the window.
        defer { try? connection.execute("PRAGMA busy_timeout=5000") }
        do {
            try connection.execute("PRAGMA journal_mode=WAL")
        } catch {
            // WAL needs mmap + shared-memory sidecar files, which some
            // filesystems (cloud-synced or network folders) can't provide.
            // The rollback journal is slower but works everywhere.
            try connection.execute("PRAGMA journal_mode=DELETE")
        }
        // WAL is durable across crashes at NORMAL; FULL adds an fsync per
        // autocommit, which the per-row sync writes paid dearly for.
        try? connection.execute("PRAGMA synchronous=NORMAL")
        try connection.execute("PRAGMA foreign_keys=ON")
        // The lazy column migrations probe every table (a `PRAGMA
        // table_info` each) and can rebuild `scenes` wholesale, all
        // synchronously before the first frame. A database stamped with the
        // current version has already been through them.
        let stamped = try connection.query("PRAGMA user_version").first?.values.first?.intValue ?? 0
        // A library a newer app (the beta) has upgraded is refused rather
        // than re-migrated and stamped back down; the stamp never lowers.
        if stamped > Self.schemaVersion {
            throw NewerLibrary(stamped: stamped, supported: Self.schemaVersion)
        }
        if stamped > 0, stamped < Self.schemaVersion,
           let folder = backupFolder ?? Self.defaultBackupFolder(for: path) {
            Self.backUp(connection, path: path, stamped: stamped, folder: folder)
        }
        try connection.executeScript(Self.schema)
        try connection.executeScript(Self.dubTakesSchema)
        try connection.executeScript(Self.voiceTakesSchema)
        try connection.executeScript(Self.telestrationsSchema)
        // Added the day the table shipped to Debug builds; no version bump.
        if try !connection.columnNames(of: "voice_takes").contains("hold_offset") {
            try connection.execute("ALTER TABLE voice_takes ADD COLUMN hold_offset REAL")
        }
        if try !connection.columnNames(of: "voice_takes").contains("occurrence") {
            try connection.execute("ALTER TABLE voice_takes ADD COLUMN occurrence INTEGER")
        }
        // Before `migrate`, so the sync triggers it builds name the column.
        if try !connection.columnNames(of: "voice_takes").contains("drive_file_id") {
            try connection.execute("ALTER TABLE voice_takes ADD COLUMN drive_file_id TEXT")
        }
        // Nano step 4: the languages the user left out of this reel (JSON
        // list of NanoLanguagePick keys); NULL is every language. Never synced.
        if try !connection.columnNames(of: "neo_reels").contains("skipped_languages") {
            try connection.execute("ALTER TABLE neo_reels ADD COLUMN skipped_languages TEXT")
        }
        // Nano: added dub languages and each dub's own passages (NanoReelLanguages). Never synced.
        if try !connection.columnNames(of: "neo_reels").contains("languages_json") {
            try connection.execute("ALTER TABLE neo_reels ADD COLUMN languages_json TEXT")
        }
        if try !connection.columnNames(of: "fight_correction_originals").contains("siblings_json") {
            try connection.execute("ALTER TABLE fight_correction_originals ADD COLUMN siblings_json TEXT")
        }
        if try !connection.columnNames(of: "fight_correction_originals").contains("added_siblings_json") {
            try connection.execute("ALTER TABLE fight_correction_originals ADD COLUMN added_siblings_json TEXT")
        }
        // Talking Head phase 2: each language version of a reel and the group
        // it belongs to. Local only (generated_videos is not synced); added
        // after schema 58 reached Debug builds, so no version bump.
        let generatedColumns = try connection.columnNames(of: "generated_videos")
        for name in ["language", "language_group_id"] where !generatedColumns.contains(name) {
            try connection.execute("ALTER TABLE generated_videos ADD COLUMN \(name) TEXT")
        }
        try connection.executeScript(Self.postedReelsSchema)
        if generatedColumns.contains("instagram_media_id") { try connection.execute(Self.postedReelsBackfill) }
        // Added the day the table shipped to Debug builds; no version bump.
        if try !connection.columnNames(of: "fight_moments").contains("actions_key") {
            try connection.execute("ALTER TABLE fight_moments ADD COLUMN actions_key TEXT")
        }
        if stamped != Self.schemaVersion {
            try Self.migrate(connection)
            if try !connection.columnNames(of: "dub_takes").contains("drive_file_id") {
                try connection.execute("ALTER TABLE dub_takes ADD COLUMN drive_file_id TEXT")
            }
            try connection.execute("""
                CREATE TABLE IF NOT EXISTS person_tag_fields (
                    person_key TEXT NOT NULL REFERENCES people(key) ON DELETE CASCADE ON UPDATE CASCADE,
                    field TEXT NOT NULL,
                    value TEXT NOT NULL,
                    provenance TEXT,
                    PRIMARY KEY (person_key, field)
                )
                """)
            if try !connection.columnNames(of: "person_tag_fields").contains("source") {
                try connection.execute("ALTER TABLE person_tag_fields ADD COLUMN source TEXT")
            }
            if try !connection.columnNames(of: "wizard_selections").contains("mini_batch") {
                try connection.execute("ALTER TABLE wizard_selections ADD COLUMN mini_batch TEXT")
            }
            if try !connection.columnNames(of: "generated_videos").contains("selection_take_id") {
                try connection.execute("ALTER TABLE generated_videos ADD COLUMN selection_take_id INTEGER REFERENCES wizard_selection_takes(id) ON DELETE SET NULL")
            }
            if try !connection.columnNames(of: "generated_videos").contains("review_flags_json") {
                try connection.execute("ALTER TABLE generated_videos ADD COLUMN review_flags_json TEXT")
            }
            // Hook variants: renders of one timeline that differ only in the
            // opening share a group id; each carries its hook's label.
            let hookColumns = try connection.columnNames(of: "generated_videos")
            for name in ["variant_group_id", "hook_label"] where !hookColumns.contains(name) {
                try connection.execute("ALTER TABLE generated_videos ADD COLUMN \(name) TEXT")
            }
            // Schema 41 (highlight history): the full WizardPlan an automatic
            // render used (area clips, B-roll, transitions, music). Local only;
            // generated_videos is not team-synced.
            if !hookColumns.contains("plan_json") {
                try connection.execute("ALTER TABLE generated_videos ADD COLUMN plan_json TEXT")
            }
            let preferenceColumns = try connection.columnNames(of: "wizard_preferences")
            for name in ["chosen_label", "rejected_label"] where !preferenceColumns.contains(name) {
                try connection.execute("ALTER TABLE wizard_preferences ADD COLUMN \(name) TEXT")
            }
            let requestColumns = try connection.columnNames(of: "analysis_runs")
            for name in ["request_hash", "request_json"] where !requestColumns.contains(name) {
                try connection.execute("ALTER TABLE analysis_runs ADD COLUMN \(name) TEXT")
            }
            let videoColumns = try connection.columnNames(of: "videos")
            for name in ["active_run_key", "active_transcription_key"] where !videoColumns.contains(name) {
                try connection.execute("ALTER TABLE videos ADD COLUMN \(name) TEXT")
            }
            // Hidden sources: removed from a team-attached profile stay on
            // record for teammates and sync, but leave this Mac's lists.
            if !videoColumns.contains("hidden") {
                try connection.execute("ALTER TABLE videos ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0")
            }
            if try !connection.columnNames(of: "analysis_passes").contains("run_key") {
                try connection.execute("ALTER TABLE analysis_passes ADD COLUMN run_key TEXT")
            }
            // Express picks are scoped to a project; legacy NULL rows are
            // adopted by the first project that writes them.
            for table in ["transcript_picks", "fight_picks"] {
                if try !connection.columnNames(of: table).contains("project_id") {
                    try connection.execute("ALTER TABLE \(table) ADD COLUMN project_id INTEGER REFERENCES projects(id) ON DELETE CASCADE")
                }
                try connection.execute("CREATE INDEX IF NOT EXISTS idx_\(table)_project ON \(table)(project_id, video_id)")
            }
            if try !connection.columnNames(of: "strike_highlights").contains("generation") {
                // Rows saved before highlights were tied to their events cannot be trusted.
                try connection.execute("DELETE FROM strike_highlights")
                try connection.execute("ALTER TABLE strike_highlights ADD COLUMN generation INTEGER NOT NULL DEFAULT 0")
            }
            let eventColumns = try connection.columnNames(of: "fight_events")
            for (name, type) in [("target_key", "TEXT"), ("end_time", "REAL"), ("outcome", "TEXT"),
                                 ("detail", "TEXT"), ("scoring_version", "INTEGER"), ("generation", "INTEGER")] {
                if !eventColumns.contains(name) {
                    try connection.execute("ALTER TABLE fight_events ADD COLUMN \(name) \(type)")
                }
            }
            // SQLite ignores foreign_keys changes within a transaction.
            try connection.execute("PRAGMA foreign_keys=OFF")
            defer { try? connection.execute("PRAGMA foreign_keys=ON") }
            try connection.transaction { [connection] in
                if stamped < 16 {
                    try connection.execute("UPDATE scenes SET favorite = 1, favorite_provider = curated_provider, favorite_model = curated_model WHERE curated = 1 AND favorite = 0")
                    try connection.execute("UPDATE scenes SET favorite_provider = curated_provider, favorite_model = curated_model WHERE curated = 1 AND favorite = 1 AND favorite_provider IS NULL")
                }
                try Self.migrateTeamSync(connection)
                if stamped < 28 { try Self.migrateFootageSync(connection) }
                try Self.migrateTranscriptionSets(connection)
                try Self.migrateTranscriptPreservation(connection)
                if stamped < 35 { try Self.migrateTranscriptEditedWords(connection) }
                if stamped < 43, try !connection.columnNames(of: "projects").contains("languages_json") {
                    try connection.execute("ALTER TABLE projects ADD COLUMN languages_json TEXT")
                }
                if stamped < 44, try !connection.columnNames(of: "videos").contains("language") {
                    try connection.execute("ALTER TABLE videos ADD COLUMN language TEXT")
                    try connection.execute("ALTER TABLE videos ADD COLUMN language_source TEXT")
                    // Transcribed videos already know their language: the
                    // active (pinned or newest) set's, not an older attempt's.
                    let activeKey = Self.resolvedTranscriptionKeySQL(videoID: "videos.id")
                    try connection.execute("""
                        UPDATE videos SET language = (
                            SELECT t.language FROM transcripts t
                            WHERE t.video_id = videos.id AND t.is_translation = 0 AND t.language != ''
                                AND t.transcription_key IS (\(activeKey))
                            ORDER BY t.start_time, t.id LIMIT 1), language_source = 'transcript'
                        WHERE language IS NULL AND EXISTS (
                            SELECT 1 FROM transcripts t WHERE t.video_id = videos.id AND t.is_translation = 0 AND t.language != ''
                                AND t.transcription_key IS (\(activeKey)))
                        """)
                }
                // Schema 52: a transcript pick can be one of several passages
                // added as a unit (see the table). Before the sync triggers
                // are rebuilt, so they name the column from this open on.
                if stamped < 52, try !connection.columnNames(of: "transcript_picks").contains("group_key") {
                    try connection.execute("ALTER TABLE transcript_picks ADD COLUMN group_key TEXT")
                }
                // Schema 46: a transcript pick can be unchecked (kept in the
                // list, left out of the footage). Schema 51: a pick records the
                // transcript set it was made on (moved below). Both columns are
                // synced, so they are added before the triggers are rebuilt;
                // added after, the update trigger was left unguarded.
                if stamped < 46, try !connection.columnNames(of: "transcript_picks").contains("kept") {
                    try connection.execute("ALTER TABLE transcript_picks ADD COLUMN kept INTEGER NOT NULL DEFAULT 1")
                }
                if stamped < 51, try !connection.columnNames(of: "transcript_picks").contains("transcription_key") {
                    try connection.execute("ALTER TABLE transcript_picks ADD COLUMN transcription_key TEXT")
                }
                try Self.migrateBrandSync(connection)
                if stamped < 49 {
                    try Self.seedFootageSync(connection, tables: SyncTable.footage.filter {
                        ["dub_takes", "dub_speaker_overrides"].contains($0.name)
                    })
                }
                // Schema 50: voice profiles join team sync, so every Mac names
                // speakers from the same remembered voices.
                // An attached profile queues the rows it already has. This does
                // not reopen the join pass (seedFootageSync): that pass lets the
                // server win over unsent edits in every table, and this table
                // is small enough to queue here.
                if stamped < 50 {
                    try connection.execute("""
                        INSERT INTO sync_outbox("table", sync_id, op)
                        SELECT 'voice_profiles', v.sync_id, 'upsert' FROM voice_profiles v
                        WHERE EXISTS (SELECT 1 FROM sync_binding)
                            AND NOT EXISTS (SELECT 1 FROM sync_outbox o WHERE o."table" = 'voice_profiles' AND o.sync_id = v.sync_id)
                        """)
                }
                // Schema 55: drawings join team sync. An attached profile
                // queues the ones it already has, as voice profiles did at 50.
                if stamped < 55 {
                    try connection.execute("""
                        INSERT INTO sync_outbox("table", sync_id, op)
                        SELECT 'telestrations', t.sync_id, 'upsert' FROM telestrations t
                        WHERE EXISTS (SELECT 1 FROM sync_binding)
                            AND NOT EXISTS (SELECT 1 FROM sync_outbox o WHERE o."table" = 'telestrations' AND o.sync_id = t.sync_id)
                        """)
                }
                // Schema 56: voice takes join team sync the same way.
                if stamped < 56 {
                    try connection.execute("""
                        INSERT INTO sync_outbox("table", sync_id, op)
                        SELECT 'voice_takes', t.sync_id, 'upsert' FROM voice_takes t
                        WHERE EXISTS (SELECT 1 FROM sync_binding)
                            AND NOT EXISTS (SELECT 1 FROM sync_outbox o WHERE o."table" = 'voice_takes' AND o.sync_id = t.sync_id)
                        """)
                }
                // Schema 57: fighter fixes (fighter_bindings) join team sync.
                // The table is new, so there is nothing to queue; the trigger
                // pass above installs its triggers.
                // Schema 58: per-language transcript reviews
                // (transcript_reviews) join team sync. New table, nothing to
                // queue; the trigger pass above installs its triggers.
                if stamped < 28 { try Self.seedFootageSync(connection) }
                // Schema 45: one scene per range on videos without a run (see
                // Database+SceneIdentity). Needs the sync triggers above.
                if stamped < 45 { try Self.mergeDuplicateScenes(connection) }
                // Schema 51: a pick records the transcript set it was made on in
                // a synced column (added above), so another Mac lists and
                // removes one set's picks, not every set's. Unreleased builds
                // kept the link in a local side table; its rows move over (the
                // update trigger queues them on an attached profile) and the
                // table goes.
                if stamped < 51 {
                    if try !connection.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'transcript_pick_sets'").isEmpty {
                        try connection.execute("""
                            UPDATE transcript_picks SET transcription_key =
                                (SELECT s.transcription_key FROM transcript_pick_sets s WHERE s.pick_id = transcript_picks.id)
                            WHERE transcription_key IS NULL
                                AND EXISTS (SELECT 1 FROM transcript_pick_sets s WHERE s.pick_id = transcript_picks.id)
                            """)
                        try connection.execute("DROP TABLE transcript_pick_sets")
                    }
                }
                // Schema 41: projects and highlight history join team sync.
                if stamped < 41 { try Self.seedFootageSync(connection, tables: SyncTable.history) }
                // Legacy orphan data must not prevent opening the profile.
                // Inspect only children of the rebuilt videos table.
                for row in try connection.query("SELECT name FROM sqlite_master WHERE type = 'table'") {
                    guard let name = row["name"]?.stringValue else { continue }
                    let quoted = name.replacingOccurrences(of: "\"", with: "\"\"")
                    if try connection.query("PRAGMA foreign_key_list(\"\(quoted)\")").contains(where: { $0["table"]?.stringValue == "videos" }),
                       try !connection.query("PRAGMA foreign_key_check(\"\(quoted)\")").isEmpty {
                        NSLog("Team Sync migration: existing foreign key violations in %@", name)
                    }
                }
                try connection.execute("PRAGMA user_version = \(Self.schemaVersion)")
            }
        }
        // After `migrate`: databases from before analysis batches gain
        // `scenes.run_id` there, and an index in the schema script would
        // fail on them before the migration could run. Outside the version
        // check: a new one needs no version bump.
        for (name, place) in Self.lateIndexes { try connection.execute("CREATE INDEX IF NOT EXISTS \(name) ON \(place)") }
        // Libraries upgraded while `kept`/`transcription_key` were added after
        // the trigger pass kept an unguarded transcript_picks update trigger.
        // Idempotent and cheap; needs no version bump.
        try Self.repairUnguardedSyncTriggers(connection)
    }

    static let lateIndexes: KeyValuePairs = [
        "idx_scenes_run": "scenes(run_id)", "idx_scenes_parent": "scenes(parent_scene_id)",
        "idx_transcript_picks_scene": "transcript_picks(scene_id)", "idx_transcript_picks_video": "transcript_picks(video_id)",
        "idx_fight_outcomes_run": "fight_outcomes(run_id)", "idx_videos_path": "videos(path)",
        "idx_generated_videos_path": "generated_videos(path)",
    ]

    /// Bump whenever `migrate` gains a step, so existing databases run it
    /// once more; the `CREATE … IF NOT EXISTS` schema script always runs.
    static let schemaVersion: Int64 = 58

    /// The library was last opened by a build with a newer schema.
    nonisolated struct NewerLibrary: LocalizedError, Equatable {
        let stamped: Int64
        let supported: Int64
        var errorDescription: String? {
            "This library was last opened by a newer Clip Builder (library version \(stamped); "
                + "this version reads up to \(supported)). Update Clip Builder, or open the library "
                + "with the newer app."
        }
    }

    /// `data/db-backups`, the folder manual backups already use, for a
    /// library under `profiles_db`; nil for a library elsewhere (a test
    /// fixture, a file opened by hand), which is not backed up unasked.
    nonisolated static func defaultBackupFolder(for path: URL) -> URL? {
        let parent = path.deletingLastPathComponent()
        guard parent.lastPathComponent == "profiles_db" else { return nil }
        return parent.deletingLastPathComponent().appendingPathComponent("db-backups", isDirectory: true)
    }

    /// The file name a backup of `path` takes before the schema upgrade to
    /// `schemaVersion`: "<profile> <date> before-v<version>.db".
    nonisolated static func backupName(for path: URL, at date: Date = Date(),
                                       reason: String = "before-v\(schemaVersion)") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let profile = path.deletingPathExtension().lastPathComponent
        return "\(profile) \(formatter.string(from: date)) \(reason).db"
    }

    /// Copies the library before `migrate` changes it, with the WAL folded
    /// in, so a schema upgrade can be undone with a file copy. A failed
    /// backup is logged, not fatal: refusing to open would lock the user out
    /// of a library the migrations have handled safely so far.
    nonisolated private static func backUp(_ connection: SQLiteConnection, path: URL, stamped: Int64,
                                           folder: URL) {
        let target = folder.appendingPathComponent(backupName(for: path))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            let quoted = target.path.replacingOccurrences(of: "'", with: "''")
            try connection.execute("VACUUM INTO '\(quoted)'")
        } catch {
            NSLog("Library backup before schema v%lld -> v%lld failed: %@", stamped, schemaVersion,
                  String(describing: error))
        }
    }

    nonisolated static func migrateTranscriptEditedWords(_ db: SQLiteConnection) throws {
        if try !db.columnNames(of: "transcripts").contains("original_words") {
            try db.execute("ALTER TABLE transcripts ADD COLUMN original_words TEXT")
        }
        for row in try db.query("SELECT * FROM transcripts WHERE original_text IS NOT NULL AND original_words IS NULL") {
            let original = row["words"]?.stringValue.flatMap { $0.data(using: .utf8) }
                .flatMap { try? JSONDecoder().decode([TranscriptWord].self, from: $0) }
            let words = TranscriptWordAlignment.realign(text: row["text"]?.stringValue ?? "", original: original,
                start: row["start_time"]?.doubleValue ?? 0, end: row["end_time"]?.doubleValue ?? 0)
            let json = try words.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try db.execute("UPDATE transcripts SET original_words = words, words = ? WHERE id = ?",
                           [json.map(SQLValue.text) ?? .null, row["id"] ?? .null])
        }
    }

    nonisolated static func migrateTranscriptPreservation(_ db: SQLiteConnection) throws {
        if try !db.columnNames(of: "transcript_backups").contains("transcription_key") {
            try db.executeScript("""
                ALTER TABLE transcript_backups RENAME TO transcript_backups_legacy;
                CREATE TABLE transcript_backups (
                    video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
                    transcription_key TEXT NOT NULL,
                    json TEXT NOT NULL,
                    created_at TEXT DEFAULT (datetime('now')),
                    PRIMARY KEY (video_id, transcription_key)
                );
                INSERT INTO transcript_backups (video_id, transcription_key, json, created_at)
                SELECT b.video_id, COALESCE(
                    (SELECT t.transcription_key FROM transcripts t WHERE t.video_id = b.video_id
                     ORDER BY CASE WHEN t.transcription_created_at = '1970-01-01T00:00:00Z' THEN 0 ELSE 1 END,
                              t.transcription_created_at, t.transcription_key LIMIT 1),
                    (SELECT t.transcription_key FROM speaker_turns t WHERE t.video_id = b.video_id
                     ORDER BY t.transcription_created_at, t.transcription_key LIMIT 1),
                    lower(hex(randomblob(16)))), b.json, b.created_at
                FROM transcript_backups_legacy b;
                DROP TABLE transcript_backups_legacy;
                """)
        }
        for table in ["transcript_features", "edit_proposals", "topic_ranges", "voice_profiles"] {
            if try !db.columnNames(of: table).contains("transcription_key") {
                try db.execute("ALTER TABLE \(table) ADD COLUMN transcription_key TEXT")
                // Existing derived data belongs to the set that was current before pins.
                try db.execute("""
                    UPDATE \(table) SET transcription_key = (
                        SELECT transcription_key FROM transcripts t WHERE t.video_id = \(table).video_id
                        ORDER BY transcription_created_at DESC, transcription_key DESC LIMIT 1)
                    """)
            }
        }
        if try !db.columnNames(of: "videos").contains("podcast_transcription_key") {
            try db.execute("ALTER TABLE videos ADD COLUMN podcast_transcription_key TEXT")
            try db.execute("""
                UPDATE videos SET podcast_transcription_key = (
                    SELECT transcription_key FROM transcripts t WHERE t.video_id = videos.id
                    ORDER BY transcription_created_at DESC, transcription_key DESC LIMIT 1)
                WHERE podcast_layout IS NOT NULL
                """)
        }
        // A person's voice in a video is one row (people merges rely on the
        // (person_key, video_id) conflict); the set key is provenance only.
        // Undo a composite key an earlier development build created.
        let voicePK = try db.query("PRAGMA table_info(voice_profiles)")
        if (voicePK.first(where: { $0["name"]?.stringValue == "transcription_key" })?["pk"]?.intValue ?? 0) > 0 {
            try db.executeScript("""
                ALTER TABLE voice_profiles RENAME TO voice_profiles_legacy;
                CREATE TABLE voice_profiles (
                    person_key TEXT NOT NULL,
                    video_id INTEGER NOT NULL REFERENCES videos(id) ON DELETE CASCADE,
                    vector_json TEXT NOT NULL, windows INTEGER NOT NULL,
                    correction_windows INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT DEFAULT (datetime('now')), transcription_key TEXT,
                    PRIMARY KEY (person_key, video_id)
                );
                INSERT OR REPLACE INTO voice_profiles (person_key, video_id, vector_json, windows, correction_windows, updated_at, transcription_key)
                SELECT person_key, video_id, vector_json, windows, correction_windows, updated_at, transcription_key
                FROM voice_profiles_legacy ORDER BY updated_at;
                DROP TABLE voice_profiles_legacy;
                """)
        }
    }

    // MARK: - Helpers

    /// DateFormatter construction is expensive; the formatter is immutable
    /// after setup and documented thread-safe, so share one instance.
    private nonisolated static let sqliteDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    nonisolated static func parseSQLiteDate(_ string: String?) -> Date? {
        string.flatMap { sqliteDateFormatter.date(from: $0) }
    }

    nonisolated static func sqliteDateString(_ date: Date) -> String {
        sqliteDateFormatter.string(from: date)
    }
}

// MARK: - Google Drive (media only; profile preferences stay in this local DB)
extension Database {
    func autoUploadNewSourcesEnabled() throws -> Bool {
        AutoDriveUpload.isEnabled(setting: try driveSetting(AutoDriveUpload.settingKey))
    }

    func setAutoUploadNewSourcesEnabled(_ enabled: Bool) throws {
        try setDriveSetting(AutoDriveUpload.settingKey, value: enabled ? "true" : "false")
    }

    func driveSetting(_ key: String) throws -> String? {
        try connection.query("SELECT value FROM drive_settings WHERE key = ?", [.text(key)]).first?["value"]?.stringValue
    }

    func setDriveSetting(_ key: String, value: String) throws {
        try connection.execute("INSERT INTO drive_settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                               [.text(key), .text(value)])
    }

    func driveSource(fileID: String) throws -> VideoRecord? {
        try connection.query("SELECT * FROM videos WHERE drive_file_id = ? LIMIT 1", [.text(fileID)])
            .first.map(Self.videoRecord)
    }

    func driveMedia(path: String) throws -> DriveMedia? {
        if let row = try connection.query("SELECT * FROM videos WHERE path = ? AND drive_file_id IS NOT NULL LIMIT 1", [.text(path)]).first {
            return Self.videoRecord(row).driveMedia
        }
        return try connection.query("SELECT * FROM generated_videos WHERE path = ? AND drive_file_id IS NOT NULL LIMIT 1", [.text(path)])
            .first.map { Self.generatedVideoRecord($0).driveMedia }
    }

    func setDriveCopy(_ media: DriveMedia, file: DriveFile) throws {
        let table = media.kind == .source ? "videos" : "generated_videos"
        try connection.execute("UPDATE \(table) SET drive_file_id = ?, drive_link = ?, drive_shared = ?, drive_offloaded = 0 WHERE id = ?",
                               [.text(file.id), .text(file.link), .integer(file.isShared ? 1 : 0), .integer(media.recordID)])
    }

    func setDriveOffloaded(_ media: DriveMedia, _ value: Bool) throws {
        let table = media.kind == .source ? "videos" : "generated_videos"
        try connection.execute("UPDATE \(table) SET drive_offloaded = ? WHERE id = ? AND drive_file_id IS NOT NULL",
                               [.integer(value ? 1 : 0), .integer(media.recordID)])
    }
}

// MARK: - Captured AI run details
extension Database {
    func saveAnalysisSettings(id: Int64, settings: AnalysisRunSettings) throws {
        var settings = settings
        settings.modelPrompts = AIRunCapture.current?.prompts ?? settings.modelPrompts
        try connection.execute("UPDATE analysis_runs SET settings_json = ? WHERE id = ?",
                               [AISettingsJSON.encode(settings).map(SQLValue.text) ?? .null, .integer(id)])
    }

    func updateAnalysisModels(id: Int64) throws {
        let row = try connection.query("SELECT video_id FROM analysis_runs WHERE id = ?", [.integer(id)]).first
        let video = try row?["video_id"]?.intValue.flatMap { try self.video(id: $0) }
        let existing = try connection.query("SELECT models_json FROM analysis_runs WHERE id = ?", [.integer(id)]).first
        var roles = AISettingsJSON.decode([AIRole].self, existing?["models_json"]?.stringValue) ?? []
        for role in AIRunCapture.current?.roles ?? [] where !roles.contains(role) { roles.append(role) }
        if let video {
            for (role, value) in [("Transcript", video.transcriptionProvenance), ("People", video.peopleProvenance), ("Naming", video.namingProvenance)] {
                if let value { roles.append(AIRole(role: role, provenance: value)) }
            }
        }
        try connection.execute("UPDATE analysis_runs SET models_json = ? WHERE id = ?", [AISettingsJSON.encode(roles).map(SQLValue.text) ?? .null, .integer(id)])
    }

    func recordSceneRole(id: Int64, role: String, provenance: AIProvenance?) throws {
        guard var provenance else { return }
        if provenance.at == nil { provenance.at = Date() }
        let row = try connection.query("SELECT models_json FROM scenes WHERE id = ?", [.integer(id)]).first
        var roles = AISettingsJSON.decode([AIRole].self, row?["models_json"]?.stringValue) ?? []
        roles.removeAll { $0.role == role }
        roles.append(AIRole(role: role, provenance: provenance))
        try connection.execute("UPDATE scenes SET models_json = ? WHERE id = ?",
                               [AISettingsJSON.encode(roles).map(SQLValue.text) ?? .null, .integer(id)])
    }

    func recordOutputRole(id: Int64, role: String, provenance: AIProvenance?) throws {
        guard var provenance else { return }
        if provenance.at == nil { provenance.at = Date() }
        let row = try connection.query("SELECT models_json, settings_json FROM generated_videos WHERE id = ?", [.integer(id)]).first
        var roles = AISettingsJSON.decode([AIRole].self, row?["models_json"]?.stringValue) ?? []
        roles.removeAll { $0.role == role }
        roles.append(AIRole(role: role, provenance: provenance))
        if var settings = AISettingsJSON.decode(WizardRunSettings.self, row?["settings_json"]?.stringValue),
           let prompts = AIRunCapture.current?.prompts {
            settings.modelPrompts.merge(prompts) { _, new in new }
            try connection.execute("UPDATE generated_videos SET settings_json = ? WHERE id = ?",
                                   [AISettingsJSON.encode(settings).map(SQLValue.text) ?? .null, .integer(id)])
        }
        try connection.execute("UPDATE generated_videos SET models_json = ? WHERE id = ?",
                               [AISettingsJSON.encode((AIRunCapture.current?.roles ?? []) + roles).map(SQLValue.text) ?? .null, .integer(id)])
    }
}
