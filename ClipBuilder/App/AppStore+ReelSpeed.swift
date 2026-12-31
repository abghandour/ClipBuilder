import Foundation

extension AppStore {
    /// Exports' Change Speed: a copy of a finished reel, a little faster. Its
    /// music is in the file already, so it gets faster too. Nothing is dubbed
    /// or lip-synced again, and the reel itself stays as it is.
    func changeSpeed(of video: GeneratedVideoRecord, to speed: Double) {
        guard let database, let speed = ReelSpeed.valid(speed) else { return }
        guard let document = timelineDocument(of: video) else {
            presentNotice("Change Speed", "This reel's timeline could not be read.")
            return
        }
        // Never faster twice: what is rushed already is only known at normal speed.
        if document.reelSpeed?.pieces != nil {
            presentNotice("Change Speed", "This reel was already made at \(ReelSpeed.label(document.reelSpeed?.speed)). Change the speed of the one at normal speed instead.")
            return
        }
        let known = scenes + referencedScenes + historyScenes
        let transitions = editingDefaults.transitions, generation = profileGeneration
        jobs.start(.changeSpeed, title: "\(ReelSpeed.label(speed)) copy of \(video.filename)", project: activeProject,
                   profileGeneration: generation, subjectID: String(video.id)) { [weak self] log in
            try await ReelSpeedCopy.make(of: video, document: document, speed: speed, known: known, transitions: transitions,
                                         database: database, log: log)
            guard let self, self.profileGeneration == generation else { return nil }
            await self.refreshAllNow()
            return nil
        }
    }
}
