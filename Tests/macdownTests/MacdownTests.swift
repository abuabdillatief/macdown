import XCTest
@testable import macdown

final class MacdownTests: XCTestCase {

    // MARK: - Antigravity Multi-Session & Split Gemini/Claude Quota Parsing

    func testMultiSessionAntigravityMergeAndSplitQuotas() throws {
        let now = Date()
        let neonJSON = """
        {
          "conversation_id": "conv-neon",
          "model": { "id": "gemini-4-neon-high", "display_name": "Gemini 4 Neon (High)", "effort": "high" },
          "workspace": { "project_dir": "/Users/dev/macdown" },
          "context_window": { "total_input_tokens": 42000, "total_output_tokens": 1800, "used_percentage": 12.5 },
          "quota": {
            "3p-weekly": { "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z", "reset_in_seconds": 0 },
            "3p-5h": { "remaining_fraction": 0.25, "reset_in_seconds": 3600 },
            "gemini-weekly": { "remaining_fraction": 0.42, "reset_in_seconds": 7200 },
            "gemini-5h": { "remaining_fraction": 0.80, "reset_in_seconds": 1800 }
          },
          "agent_state": "working",
          "plan_tier": "Ultra",
          "email": "rendra@example.com"
        }
        """
        let hydrogenJSON = """
        {
          "conversation_id": "conv-hydrogen",
          "model": { "id": "gemini-4-hydrogen", "display_name": "Gemini 4 Hydrogen" },
          "workspace": { "project_dir": "/Users/dev/portfolio" },
          "context_window": { "total_input_tokens": 11000, "total_output_tokens": 900, "used_percentage": 5.2 },
          "agent_state": "idle"
        }
        """
        let neonSnap = try XCTUnwrap(TelemetryParsers.parseAntigravityStatusLine(data: Data(neonJSON.utf8), now: now))
        let hydroSnap = try XCTUnwrap(TelemetryParsers.parseAntigravityStatusLine(data: Data(hydrogenJSON.utf8), now: now.addingTimeInterval(-30)))

        // Split Gemini vs Claude quotas sorted deterministically: Gemini 5h -> Gemini Weekly -> Claude 5h -> Claude Weekly
        XCTAssertEqual(neonSnap.quotas.map(\.family), [.gemini, .gemini, .claude, .claude])
        XCTAssertEqual(neonSnap.quotas.map(\.windowLabel), ["5h", "Weekly", "5h", "Weekly"])
        XCTAssertEqual(neonSnap.quotas.map(\.label), ["Gemini · 5h", "Gemini · Weekly", "Claude · 5h", "Claude · Weekly"])
        XCTAssertNil(neonSnap.quotas[3].formattedResetCountdown())

        let duplicateHydroTranscript = try XCTUnwrap(
            TelemetryParsers.parseAntigravityTranscriptSession(
                conversationID: "conv-hydrogen",
                lines: [#"{"type":"PLANNER_RESPONSE","model":"gemini-4-hydrogen","input_tokens":100,"output_tokens":20}"#],
                fileModifiedAt: now.addingTimeInterval(-120),
                now: now
            )
        )
        let carbonTranscript = try XCTUnwrap(
            TelemetryParsers.parseAntigravityTranscriptSession(
                conversationID: "conv-carbon",
                lines: [#"{"type":"PLANNER_RESPONSE","model":"gemini-4-carbon-medium","input_tokens":9500,"output_tokens":1200}"#],
                fileModifiedAt: now.addingTimeInterval(-60),
                now: now
            )
        )

        let merged = try XCTUnwrap(
            TelemetryParsers.mergeAntigravitySessions(
                liveSnapshots: [neonSnap, hydroSnap],
                transcriptSessions: [duplicateHydroTranscript, carbonTranscript],
                configuredModel: "Orchestrator (Neon)",
                now: now
            )
        )

        XCTAssertEqual(merged.sessions.count, 3)
        XCTAssertEqual(merged.sessions[0].id, "conv-neon")
        XCTAssertEqual(merged.sessions[1].id, "conv-hydrogen")
        XCTAssertTrue(merged.sessions[1].isLive)
        XCTAssertEqual(merged.sessions[2].id, "conv-carbon")
        XCTAssertEqual(merged.quotas.count, 4)
        XCTAssertEqual(try XCTUnwrap(merged.minimumRemainingQuotaPercent), 25.0, accuracy: 0.01)
    }

    // MARK: - NowPlayingState Progression & Multi-Source Sorting

    func testNowPlayingStateElapsedAndSorting() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var playing = NowPlayingState(
            id: "spotify",
            title: "Midnight City",
            artist: "M83",
            isPlaying: true,
            playbackRate: 1.0,
            duration: 243,
            elapsedTime: 100,
            elapsedTimestamp: base,
            sourceAppName: "Spotify"
        )
        XCTAssertTrue(playing.hasActiveMedia)
        XCTAssertEqual(playing.liveElapsedTime(at: base.addingTimeInterval(15)), 115, accuracy: 0.01)
        XCTAssertEqual(playing.liveElapsedTime(at: base.addingTimeInterval(500)), 243, accuracy: 0.01)

        playing.isPlaying = false
        XCTAssertEqual(playing.liveElapsedTime(at: base.addingTimeInterval(30)), 100, accuracy: 0.01)

        XCTAssertEqual(NowPlayingState.formatTime(0), "0:00")
        XCTAssertEqual(NowPlayingState.formatTime(125), "2:05")
        XCTAssertEqual(NowPlayingState.formatTime(3665), "1:01:05")

        let empty = NowPlayingState(id: "empty", title: "   ", isPlaying: true, sourceAppName: "Void")
        let pausedPrimary = NowPlayingState(id: "arc", title: "Lo-fi", isPlaying: false, elapsedTimestamp: base, sourceAppName: "Arc")
        let playingSecondary = NowPlayingState(id: "spotify", title: "Track 2", isPlaying: true, elapsedTimestamp: base.addingTimeInterval(-10), sourceAppName: "Spotify")
        let pausedNewer = NowPlayingState(id: "music", title: "Song", isPlaying: false, elapsedTimestamp: base.addingTimeInterval(20), sourceAppName: "Music")

        let sorted = NowPlayingState.sortPlayers([empty, pausedNewer, pausedPrimary, playingSecondary], primaryID: "arc")
        XCTAssertEqual(sorted.map(\.id), ["spotify", "arc", "music"])
    }

    // MARK: - AntigravityConfigService v3 Hook & Remembered Accounts

    func testConfigServiceV3HookAndRememberedAccounts() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macdown-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let agySettings = tempDir.appendingPathComponent("agy-settings.json")
        let claudeSettings = tempDir.appendingPathComponent("claude-settings.json")
        let supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
        let configDir = tempDir.appendingPathComponent("config", isDirectory: true)
        let gcloudDir = tempDir.appendingPathComponent("gcloud/configurations", isDirectory: true)
        try FileManager.default.createDirectory(at: gcloudDir, withIntermediateDirectories: true)

        try "[core]\naccount = work@company.com\nproject = my-gcp-proj\n"
            .write(to: gcloudDir.appendingPathComponent("config_work"), atomically: true, encoding: .utf8)

        let initialAgy: [String: Any] = [
            "model": "Orchestrator (Neon)",
            "statusLine": [
                "type": "command",
                "command": "/usr/local/bin/my-existing-statusline.sh",
                "enabled": true
            ]
        ]
        try JSONSerialization.data(withJSONObject: initialAgy, options: [.prettyPrinted]).write(to: agySettings)

        let service = AntigravityConfigService(
            agySettingsURL: agySettings,
            claudeSettingsURL: claudeSettings,
            appSupportDir: supportDir,
            configDir: configDir,
            gcloudConfigurationsDir: gcloudDir
        )

        service.recordSeenAccount(email: "personal@gmail.com", planTier: "Ultra")
        try service.addRememberedAccount(email: "alt@gmail.com", label: "Alt")
        let accounts = service.loadRememberedAccounts()
        XCTAssertEqual(accounts.count, 3)
        XCTAssertTrue(accounts.contains(where: { $0.email == "personal@gmail.com" && $0.planTier == "Ultra" }))
        XCTAssertTrue(accounts.contains(where: { $0.email == "alt@gmail.com" && $0.label == "Alt" }))
        XCTAssertTrue(accounts.contains(where: { $0.email == "work@company.com" && $0.authKind == .gcloudADC && $0.gcloudConfigName == "work" }))

        try service.removeRememberedAccount(id: "oauth:alt@gmail.com")
        XCTAssertFalse(service.loadRememberedAccounts().contains(where: { $0.email == "alt@gmail.com" }))

        try service.installAntigravityStatusLineHook()
        let bridgeContents = try String(contentsOf: service.agyBridgeScriptURL, encoding: .utf8)
        XCTAssertTrue(bridgeContents.contains("macdown-hook-v3"))
        XCTAssertTrue(bridgeContents.contains("|| true"))

        try service.uninstallAntigravityStatusLineHook()
        let restoredJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: agySettings)) as? [String: Any])
        let restoredStatusLine = try XCTUnwrap(restoredJSON["statusLine"] as? [String: Any])
        XCTAssertEqual(restoredStatusLine["command"] as? String, "/usr/local/bin/my-existing-statusline.sh")
    }

    // MARK: - QuickTerminalService ANSI Stripping & Unified Notch Geometry

    func testTerminalStripANSIAndUnifiedGeometry() throws {
        let colored = "\u{1B}[32mhello\u{1B}[0m \u{1B}[1;34mworld\u{1B}[0m"
        XCTAssertEqual(QuickTerminalService.stripANSI(colored), "hello world")

        let extFrame = CGRect(x: 1728, y: 0, width: 3840, height: 2160)
        let revealed = NotchGeometry.revealedInteractiveRectInScreen(for: extFrame, topOffset: 0)
        XCTAssertEqual(revealed.width, NotchGeometry.expandedCardSize.width, accuracy: 0.1)
        XCTAssertEqual(revealed.height, NotchGeometry.expandedCardSize.height, accuracy: 0.1)

        let legacyJSON = #"{"displayStyle":"alwaysFlush","launchAtLogin":true}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.autoHideNotch)
        XCTAssertTrue(decoded.showTopBezelCap)
        XCTAssertTrue(decoded.showMediaCaptions)
    }

    // MARK: - Captions & Synced Lyrics Parsers

    func testCaptionsAndLyricsParsers() throws {
        // 1. LRC parsing with multi-timestamp chorus lines
        let lrc = """
        [ti:Midnight City]
        [00:10.50]Waiting in a car
        [00:20.00][01:05.25]The night city grows
        """
        let lrcLines = CaptionAndLyricsService.parseLRC(lrc)
        XCTAssertEqual(lrcLines.count, 3)
        XCTAssertEqual(lrcLines[0].text, "Waiting in a car")
        XCTAssertEqual(lrcLines[0].startTime, 10.5, accuracy: 0.01)
        XCTAssertEqual(lrcLines[1].startTime, 20.0, accuracy: 0.01)
        XCTAssertEqual(lrcLines[2].startTime, 65.25, accuracy: 0.01)

        let track = MediaCaptionTrack(trackKey: "k", source: .lrclibSynced, language: "en", lines: lrcLines, isSynced: true)
        XCTAssertNil(track.activeLineIndex(at: 5.0))
        XCTAssertEqual(track.activeLineIndex(at: 12.0), 0)
        XCTAssertEqual(track.activeLineIndex(at: 21.0), 1)
        XCTAssertEqual(track.activeLineIndex(at: 70.0), 2)

        // 2. Clean YouTube title metadata
        let cleaned = CaptionAndLyricsService.cleanTrackMetadata(
            title: "Joji - is anybody there for you (Original Lyric Video)",
            artist: "Joji - Topic"
        )
        XCTAssertEqual(cleaned.artist, "Joji")
        XCTAssertEqual(cleaned.track, "is anybody there for you")

        // 3. YouTube video ID extraction
        XCTAssertEqual(CaptionAndLyricsService.extractYouTubeVideoID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=12s"), "dQw4w9WgXcQ")
        XCTAssertEqual(CaptionAndLyricsService.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=abcdefghijk"), "abcdefghijk")
        XCTAssertEqual(CaptionAndLyricsService.extractYouTubeVideoID(from: "https://youtu.be/12345678901"), "12345678901")

        // 4. YouTube JSON3 & XML caption parsing
        let json3 = """
        {"events":[{"tStartMs":1500,"dDurationMs":2000,"segs":[{"utf8":"Hello "},{"utf8":"world"}]}]}
        """
        let jLines = CaptionAndLyricsService.parseYouTubeJSON3Captions(data: Data(json3.utf8))
        XCTAssertEqual(jLines.count, 1)
        XCTAssertEqual(jLines[0].text, "Hello world")
        XCTAssertEqual(jLines[0].startTime, 1.5, accuracy: 0.01)

        let xml = #"<transcript><text start="3.2" dur="2.5">It&#39;s &amp; working</text></transcript>"#
        let xLines = CaptionAndLyricsService.parseYouTubeXMLCaptions(xml: xml)
        XCTAssertEqual(xLines.count, 1)
        XCTAssertEqual(xLines[0].text, "It's & working")
        XCTAssertEqual(xLines[0].startTime, 3.2, accuracy: 0.01)
    }

    @MainActor
    func testTodoStorePersistenceAndSorting() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macdown-todo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("todos.json")
        let store = TodoStore(fileURL: fileURL)
        store.add("Ship macdown")
        store.add("Urgent fix", starred: true)
        store.add("Done task")
        if let doneItem = store.items.first(where: { $0.title == "Done task" }) {
            store.toggleCompleted(id: doneItem.id)
        }

        XCTAssertEqual(store.activeCount, 2)
        XCTAssertEqual(store.completedCount, 1)
        XCTAssertEqual(store.sortedItems.map(\.title), ["Urgent fix", "Ship macdown", "Done task"])

        // Reload from disk
        let reloaded = TodoStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.sortedItems.map(\.title), ["Urgent fix", "Ship macdown", "Done task"])
        reloaded.clearCompleted()
        XCTAssertEqual(reloaded.items.count, 2)
    }
}
