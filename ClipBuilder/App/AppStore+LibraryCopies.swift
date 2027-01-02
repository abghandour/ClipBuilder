import AppKit
import Foundation

// MARK: - Daily library copies and the way back (Settings › General)

extension AppStore {
    var libraryURL: URL { SettingsStore.databaseURL(profileName: activeProfile.profileName) }

    func refreshLibraryCopies() async {
        guard let folder = LibraryCopies.folder(for: libraryURL) else { return libraryCopies = [] }
        libraryCopies = await Task.detached(priority: .utility) { LibraryCopies.all(in: folder) }.value
    }

    /// One copy a day, a little after the library opened and while the app
    /// stays open overnight. Replaced whenever another profile opens.
    func scheduleDailyLibraryCopy() {
        libraryCopyTask?.cancel()
        guard !BugReporting.isTestHost, database != nil else { return }
        libraryCopyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                guard let self else { return }
                await refreshLibraryCopies()
                if !Task.isCancelled, LibraryCopies.isDue(libraryCopies) { await copyLibraryNow(asked: false) }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func copyLibraryNow(asked: Bool = true) async {
        guard !isLibraryBusy else { return }
        isCopyingLibrary = true
        defer { isCopyingLibrary = false }
        let library = libraryURL, name = activeProfile.profileName
        do {
            try await LibraryCopies.make(library: library, profile: ProfileStore.profileURL(name: name), settings: SettingsStore.settingsURL)
            logEvent("app", "Library copied: \(name)")
        } catch is LibraryCopies.Damaged where !asked {
            // Once per launch: the hourly check must not repeat itself.
            if !reportedDamagedLibrary {
                reportedDamagedLibrary = true
                presentNotice("The library may be damaged", "Today's copy of \(name) failed its check, so the earlier copies are kept. "
                    + "Go back to one in Settings › General › Library Copies if things are missing.")
            }
        } catch {
            if asked { presentError("Could not copy the library", error) } else { ErrorLog.record("Library", "Daily copy failed: \(error.localizedDescription)") }
        }
        await refreshLibraryCopies()
    }

    /// Replaces the open library with a copy, after keeping one of it as it is now.
    func goBack(to copy: LibraryCopies.Copy) async {
        guard !isLibraryBusy else { return }
        guard workUsingLibrary.isEmpty else {
            return presentError("Wait for the running work to end, or stop it, before going back to a copy.")
        }
        isCopyingLibrary = true
        closingLibrary = activeProfile.profileName
        defer { isCopyingLibrary = false; closingLibrary = nil }
        let name = activeProfile.profileName, library = libraryURL, profile = ProfileStore.profileURL(name: name)
        do {
            try await LibraryCopies.verify(copy)
            await flushForTermination()
            // Another profile can have been opened meanwhile.
            guard activeProfile.profileName == name else { return }
            let before = try await keepLibraryAsItIs(library, profile: profile, reason: "before going back", keeping: copy.url)
            guard activeProfile.profileName == name else { return }
            // Work can have started while the copies were checked and made.
            guard workUsingLibrary.isEmpty else {
                return presentError("Something started running meanwhile, so nothing was changed. Go back to the copy when it is done.")
            }
            guard try await reopenLibrary(of: name, after: {
                try LibraryCopies.putBack(copy, library: library, profile: profile)
                if let restored = ProfileStore.load(name: name) {
                    self.activeProfile = restored
                    if let index = self.profiles.firstIndex(where: { $0.profileName == name }) { self.profiles[index] = restored }
                }
            }) else { return }
            await takeInPaidVoices(from: before.database)
            await refreshLibraryCopies()
            presentNotice("Library is back", "\(name) is as it was on \(copy.date.formatted(date: .long, time: .shortened)). "
                + before.place(listed: "A copy of how it was a moment ago is in the same list.")
                + (activeProfile.teamID == nil ? "" : " The next sync brings back what your team has changed since."))
        } catch {
            presentError("Could not go back to the copy", error)
        }
    }

    /// What a library was before its files were replaced.
    struct KeptLibrary {
        var database: URL
        /// Too damaged for Library Copies: its files are kept in a folder instead.
        var isDamaged = false

        /// Where it is, for a notice; `listed` is the sentence for an ordinary copy.
        func place(listed: String) -> String {
            guard isDamaged else { return listed }
            return "The library was damaged, so its files were kept as they were in \(database.deletingLastPathComponent().path)."
        }
    }

    /// Keeps a library before its files are replaced. Named by the caller:
    /// another profile can be open by the time this runs. Anything but damage
    /// (a full disk, a busy file) is thrown, so nothing is replaced uncopied.
    func keepLibraryAsItIs(_ library: URL, profile: URL, reason: String, keeping: URL? = nil) async throws -> KeptLibrary {
        do {
            guard let copy = try await LibraryCopies.make(library: library, profile: profile, settings: SettingsStore.settingsURL,
                                                          reason: reason, keeping: keeping) else {
                throw ScriptError.invalid("The library could not be copied first, so nothing was changed.")
            }
            return KeptLibrary(database: copy.url.appendingPathComponent(LibraryCopies.libraryName))
        } catch where LibraryCopies.isDamage(error) {
            return KeptLibrary(database: try await LibraryCopies.keepDamaged(library: library, profile: profile, settings: SettingsStore.settingsURL),
                               isDamaged: true)
        }
    }

    /// What was bought in the library just replaced is not bought again.
    func takeInPaidVoices(from before: URL) async {
        guard let database else { return }
        do { try await database.takeInPaidVoices(from: before) } catch {
            ErrorLog.record("Library", "Could not keep the voices bought since: \(error.localizedDescription)")
        }
    }

    /// Closes the open library, lets `change` replace its files, and opens it
    /// again. False, with nothing changed, when another profile was opened meanwhile.
    /// The caller sets `closingLibrary`, so this one cannot be opened in between.
    func reopenLibrary(of name: String, after change: @escaping () throws -> Void) async throws -> Bool {
        guard activeProfile.profileName == name else { return false }
        // What is still loading from the old library stops here.
        profileGeneration &+= 1
        await teamSync.endAutomaticSync()
        guard activeProfile.profileName == name else { return false }
        let open = database
        database = nil
        await closeLibraries(of: name, and: open)
        guard activeProfile.profileName == name else { return false }
        builder.cancelPendingAutosave()
        var failure: Error?
        switchProfile(named: name) {
            do { try change() } catch { failure = error }
        }
        if let failure { throw failure }
        return true
    }

    /// Really closed, not only let go of: a connection left open would tidy
    /// away the new library's own files when it ends.
    func closeLibraries(of name: String, and open: Database? = nil) async {
        let opened = (openedLibraries.removeValue(forKey: name) ?? []).compactMap(\.database)
        await googleDrive.detach(profile: name, closing: opened + (open.map { [$0] } ?? []))
    }

    // MARK: Running work

    /// What is running or starts by itself, in words.
    var runningWork: [String] { work(waitingReels: NanoReelQueue.starting(nano.queue, projectID: activeProjectID)) }

    /// What quitting now would lose: reels on hold or of another project too.
    var workLostByQuitting: [String] { work(waitingReels: nano.queue.count) }

    /// What must end before the library's files are replaced. A team sync is
    /// safe to quit in, not to replace the library under.
    var workUsingLibrary: [String] {
        RunningWork.names(StatusBarSummary.activities(store: self), safe: [], waitingReels: NanoReelQueue.starting(nano.queue, projectID: activeProjectID))
            + jobs.stillStopping() + (teamSync.usesLibrary ? ["Team sync"] : [])
    }

    private func work(waitingReels: Int) -> [String] {
        RunningWork.names(StatusBarSummary.activities(store: self), safe: Set(jobs.running.filter { $0.kind == .teamSync }.map { "job-\($0.id)" }),
                          waitingReels: waitingReels)
            + jobs.stillStopping(except: .teamSync)
            + (closingLibrary.map { ["The library of \($0) is being replaced or deleted"] } ?? [])
    }

    /// "Quit When Done": quits by itself once nothing runs any more.
    func quitWhenDone() {
        quitWhenDoneTask?.cancel()
        quitsWhenDone = true
        quitWhenDoneTask = Task { [weak self] in
            var quiet = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { return }
                // Twice in a row: one step often starts the next.
                quiet = runningWork.isEmpty ? quiet + 1 : 0
                guard quiet >= 2 else { continue }
                guard workLostByQuitting.isEmpty else {
                    // Put on hold since, or of another project: nothing starts them.
                    stayOpen()
                    presentNotice("Clip Builder stayed open", "The running work is done, but there are \(workLostByQuitting.joined(separator: ", ")) in Nano. Make or remove them, or quit again to drop them.")
                    return
                }
                await flushForTermination()
                // Stay Open, or new work, while it was saving.
                guard !Task.isCancelled, quitsWhenDone else { return }
                guard runningWork.isEmpty, workLostByQuitting.isEmpty else { quiet = 0; continue }
                hasFlushedForTermination = true
                NSApp.terminate(nil)
                return
            }
        }
    }

    func stayOpen() {
        quitWhenDoneTask?.cancel()
        quitWhenDoneTask = nil
        quitsWhenDone = false
    }
}

/// The rules for what counts as work worth asking about.
nonisolated enum RunningWork {
    /// Short reads that start again by themselves and lose nothing.
    static let harmless: Set<String> = ["project", "drive-connect", "instagram-reports", "instagram-connect"]

    static func names(_ activities: [StatusBarSummary.Activity], safe: Set<String>, waitingReels: Int) -> [String] {
        var names = activities.filter { !harmless.contains($0.id) && !safe.contains($0.id) }.map(\.detail)
        if waitingReels > 0 { names.append(waitingReels == 1 ? "1 more reel waiting to be made" : "\(waitingReels) more reels waiting to be made") }
        return names
    }

    /// `canWait`: something of it ends by itself, so Quit When Done is offered.
    static func title(_ names: [String], canWait: Bool = true) -> String {
        guard canWait else { return "Some reels are not made yet" }
        return names.count == 1 ? "Something is still running" : "\(names.count) things are still running"
    }

    static func message(_ names: [String], canWait: Bool = true) -> String {
        let shown = names.prefix(5).map { "• " + $0 }, rest = names.count - shown.count
        return (shown + (rest > 0 ? ["• and \(rest) more"] : [])).joined(separator: "\n")
            + (canWait ? "\n\nQuitting now stops this work. Quit When Done lets it finish and then closes the app."
               : "\n\nThey are on hold or belong to another project. Quitting drops them from the list.")
    }
}
