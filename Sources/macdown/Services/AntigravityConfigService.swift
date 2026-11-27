import AppKit
import Foundation

enum AntigravitySwitchMode {
    case antigravityApp
    case cliTerminal
}

final class AntigravityConfigService {
    let agySettingsURL: URL
    let claudeSettingsURL: URL
    let appSupportDir: URL
    let configDir: URL
    let gcloudConfigurationsDir: URL

    var liveDir: URL { appSupportDir.appendingPathComponent("live", isDirectory: true) }
    var agyLiveSessionsDir: URL { liveDir.appendingPathComponent("antigravity", isDirectory: true) }
    var backupsDir: URL { appSupportDir.appendingPathComponent("backups", isDirectory: true) }
    var rememberedAccountsURL: URL { appSupportDir.appendingPathComponent("accounts.json") }
    var agyLiveJSONURL: URL { liveDir.appendingPathComponent("antigravity.json") }
    var claudeLiveJSONURL: URL { liveDir.appendingPathComponent("claude.json") }
    var agyBridgeScriptURL: URL { configDir.appendingPathComponent("agy-statusline-bridge.sh") }
    var claudeBridgeScriptURL: URL { configDir.appendingPathComponent("claude-statusline-bridge.sh") }
    var agyPrevStatusLineBackupURL: URL { backupsDir.appendingPathComponent("agy-statusline-prev.json") }
    var claudePrevStatusLineBackupURL: URL { backupsDir.appendingPathComponent("claude-statusline-prev.json") }

    init(
        agySettingsURL: URL? = nil,
        claudeSettingsURL: URL? = nil,
        appSupportDir: URL? = nil,
        configDir: URL? = nil,
        gcloudConfigurationsDir: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.agySettingsURL = agySettingsURL
            ?? home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        self.claudeSettingsURL = claudeSettingsURL
            ?? home.appendingPathComponent(".claude/settings.json")
        let defaultSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.appSupportDir = appSupportDir
            ?? defaultSupport.appendingPathComponent("macdown", isDirectory: true)
        self.configDir = configDir
            ?? home.appendingPathComponent(".config/macdown", isDirectory: true)
        self.gcloudConfigurationsDir = gcloudConfigurationsDir
            ?? home.appendingPathComponent(".config/gcloud/configurations", isDirectory: true)
    }

    // MARK: - Antigravity settings.json

    func readUseG1Credits() -> Bool {
        let dict = readJSONObject(at: agySettingsURL) ?? [:]
        return (dict["useG1Credits"] as? Bool) ?? false
    }

    func setUseG1Credits(_ enabled: Bool) throws {
        var dict = readJSONObject(at: agySettingsURL) ?? [:]
        dict["useG1Credits"] = enabled
        try writeJSONObject(dict, to: agySettingsURL)
    }

    func readConfiguredModel() -> String? {
        let dict = readJSONObject(at: agySettingsURL) ?? [:]
        return dict["model"] as? String
    }

    // MARK: - Remembered Accounts (Non-Secret Metadata + Documented gcloud Configs)

    func loadRememberedAccounts() -> [RememberedAccount] {
        var byID: [String: RememberedAccount] = [:]

        if let data = try? Data(contentsOf: rememberedAccountsURL),
           let decoded = try? JSONDecoder().decode([RememberedAccount].self, from: data) {
            for acc in decoded {
                byID[acc.id] = acc
            }
        }

        // Auto-discover documented plain-text gcloud configuration names/emails (no tokens read).
        if let files = try? FileManager.default.contentsOfDirectory(at: gcloudConfigurationsDir, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("config_") {
                let configName = String(file.lastPathComponent.dropFirst("config_".count))
                guard !configName.isEmpty,
                      let text = try? String(contentsOf: file, encoding: .utf8) else {
                    continue
                }
                var email: String?
                var project: String?
                for line in text.components(separatedBy: .newlines) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("account =") {
                        email = trimmed.replacingOccurrences(of: "account =", with: "").trimmingCharacters(in: .whitespaces)
                    } else if trimmed.hasPrefix("project =") {
                        project = trimmed.replacingOccurrences(of: "project =", with: "").trimmingCharacters(in: .whitespaces)
                    }
                }
                if let email, !email.isEmpty {
                    let id = "gcloud:\(configName)"
                    if byID[id] == nil {
                        byID[id] = RememberedAccount(
                            id: id,
                            email: email,
                            label: project ?? configName,
                            planTier: "Vertex",
                            authKind: .gcloudADC,
                            gcloudConfigName: configName,
                            lastSeen: .distantPast
                        )
                    }
                }
            }
        }

        return byID.values.sorted { lhs, rhs in
            if lhs.lastSeen != rhs.lastSeen {
                return lhs.lastSeen > rhs.lastSeen
            }
            return lhs.email.localizedCaseInsensitiveCompare(rhs.email) == .orderedAscending
        }
    }

    func recordSeenAccount(email: String, planTier: String?) {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var accounts = loadStoredAccountsOnly()
        let id = "oauth:\(trimmed.lowercased())"
        if let idx = accounts.firstIndex(where: { $0.id == id || $0.email.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            accounts[idx].lastSeen = Date()
            if let planTier, !planTier.isEmpty {
                accounts[idx].planTier = planTier
            }
        } else {
            accounts.append(RememberedAccount(
                id: id,
                email: trimmed,
                label: nil,
                planTier: planTier,
                authKind: .googleOAuth,
                gcloudConfigName: nil,
                lastSeen: Date()
            ))
        }
        try? saveStoredAccounts(accounts)
    }

    func addRememberedAccount(email: String, label: String?) throws {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else { return }
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)

        var accounts = loadStoredAccountsOnly()
        let id = "oauth:\(trimmedEmail.lowercased())"
        if let idx = accounts.firstIndex(where: { $0.id == id || $0.email.caseInsensitiveCompare(trimmedEmail) == .orderedSame }) {
            if let trimmedLabel, !trimmedLabel.isEmpty {
                accounts[idx].label = trimmedLabel
            }
            accounts[idx].lastSeen = Date()
        } else {
            accounts.append(RememberedAccount(
                id: id,
                email: trimmedEmail,
                label: (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil,
                planTier: nil,
                authKind: .googleOAuth,
                gcloudConfigName: nil,
                lastSeen: Date()
            ))
        }
        try saveStoredAccounts(accounts)
    }

    func removeRememberedAccount(id: String) throws {
        var accounts = loadStoredAccountsOnly()
        accounts.removeAll { $0.id == id }
        try saveStoredAccounts(accounts)
    }

    @MainActor
    func switchToRememberedAccount(_ account: RememberedAccount, mode: AntigravitySwitchMode = .cliTerminal) -> String {
        if account.authKind == .gcloudADC, let configName = account.gcloudConfigName {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["gcloud", "config", "configurations", "activate", configName]
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    return "Activated gcloud profile '\(configName)' (\(account.email))"
                }
                return "gcloud activate exited with code \(process.terminationStatus)"
            } catch {
                return "Failed to run gcloud: \(error.localizedDescription)"
            }
        }

        _ = triggerGuidedAccountSwitch(mode: mode, targetEmail: account.email)
        return "Choose \(account.email) after /logout in Google OAuth sign-in."
    }

    private func loadStoredAccountsOnly() -> [RememberedAccount] {
        guard let data = try? Data(contentsOf: rememberedAccountsURL),
              let decoded = try? JSONDecoder().decode([RememberedAccount].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveStoredAccounts(_ accounts: [RememberedAccount]) throws {
        try FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(accounts)
        try data.write(to: rememberedAccountsURL, options: .atomic)
    }

    // MARK: - Antigravity Live StatusLine Hook

    func isAntigravityStatusLineHookInstalled() -> Bool {
        guard let dict = readJSONObject(at: agySettingsURL),
              let statusLine = dict["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else {
            return false
        }
        let enabled = (statusLine["enabled"] as? Bool) ?? true
        return enabled && command.contains(agyBridgeScriptURL.lastPathComponent)
    }

    func upgradeInstalledHookIfNeeded() {
        guard isAntigravityStatusLineHookInstalled(),
              let existingScript = try? String(contentsOf: agyBridgeScriptURL, encoding: .utf8),
              !existingScript.contains("macdown-hook-v3") else {
            return
        }
        try? installAntigravityStatusLineHook()
    }

    func installAntigravityStatusLineHook() throws {
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agyLiveSessionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        var dict = readJSONObject(at: agySettingsURL) ?? [:]
        var existingCommand: String?

        if let existingStatusLine = dict["statusLine"] as? [String: Any] {
            if let cmd = existingStatusLine["command"] as? String,
               !cmd.contains(agyBridgeScriptURL.lastPathComponent) {
                existingCommand = cmd
                try writeJSONObject(existingStatusLine, to: agyPrevStatusLineBackupURL)
            } else if let prev = readJSONObject(at: agyPrevStatusLineBackupURL),
                      let cmd = prev["command"] as? String {
                existingCommand = cmd
            }
        }

        let bridgeScript = makeBridgeScript(
            liveOutputPath: agyLiveJSONURL.path,
            sessionDirPath: agyLiveSessionsDir.path,
            chainedCommand: existingCommand
        )
        try bridgeScript.write(to: agyBridgeScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agyBridgeScriptURL.path)

        var newStatusLine = (dict["statusLine"] as? [String: Any]) ?? [:]
        newStatusLine["type"] = "command"
        newStatusLine["command"] = agyBridgeScriptURL.path
        newStatusLine["enabled"] = true
        if newStatusLine["stack_with_default"] == nil {
            newStatusLine["stack_with_default"] = true
        }
        dict["statusLine"] = newStatusLine
        try writeJSONObject(dict, to: agySettingsURL)
    }

    func uninstallAntigravityStatusLineHook() throws {
        guard var dict = readJSONObject(at: agySettingsURL) else { return }
        if let prev = readJSONObject(at: agyPrevStatusLineBackupURL) {
            dict["statusLine"] = prev
        } else {
            dict.removeValue(forKey: "statusLine")
        }
        try writeJSONObject(dict, to: agySettingsURL)
        try? FileManager.default.removeItem(at: agyBridgeScriptURL)
    }

    // MARK: - Claude Live StatusLine Hook

    func isClaudeStatusLineHookInstalled() -> Bool {
        guard let dict = readJSONObject(at: claudeSettingsURL),
              let statusLine = dict["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String else {
            return false
        }
        return command.contains(claudeBridgeScriptURL.lastPathComponent)
    }

    func installClaudeStatusLineHook() throws {
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        var dict = readJSONObject(at: claudeSettingsURL) ?? [:]
        var existingCommand: String?

        if let existingStatusLine = dict["statusLine"] as? [String: Any] {
            if let cmd = existingStatusLine["command"] as? String,
               !cmd.contains(claudeBridgeScriptURL.lastPathComponent) {
                existingCommand = cmd
                try writeJSONObject(existingStatusLine, to: claudePrevStatusLineBackupURL)
            } else if let prev = readJSONObject(at: claudePrevStatusLineBackupURL),
                      let cmd = prev["command"] as? String {
                existingCommand = cmd
            }
        }

        let bridgeScript = makeBridgeScript(
            liveOutputPath: claudeLiveJSONURL.path,
            sessionDirPath: nil,
            chainedCommand: existingCommand
        )
        try bridgeScript.write(to: claudeBridgeScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claudeBridgeScriptURL.path)

        var newStatusLine = (dict["statusLine"] as? [String: Any]) ?? [:]
        newStatusLine["type"] = "command"
        newStatusLine["command"] = claudeBridgeScriptURL.path
        dict["statusLine"] = newStatusLine
        try writeJSONObject(dict, to: claudeSettingsURL)
    }

    func uninstallClaudeStatusLineHook() throws {
        guard var dict = readJSONObject(at: claudeSettingsURL) else { return }
        if let prev = readJSONObject(at: claudePrevStatusLineBackupURL) {
            dict["statusLine"] = prev
        } else {
            dict.removeValue(forKey: "statusLine")
        }
        try writeJSONObject(dict, to: claudeSettingsURL)
        try? FileManager.default.removeItem(at: claudeBridgeScriptURL)
    }

    // MARK: - Guided Official Account Switch

    @MainActor
    func triggerGuidedAccountSwitch(mode: AntigravitySwitchMode, targetEmail: String? = nil) -> String {
        switch mode {
        case .antigravityApp:
            let appURL = URL(fileURLWithPath: "/Applications/Antigravity.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
                if let targetEmail {
                    return "Opened Antigravity.app — sign out and select \(targetEmail)."
                }
                return "Opened Antigravity.app — use Sign out in Settings to switch Google account."
            }
            return "Antigravity.app not found in /Applications."
        case .cliTerminal:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("/logout", forType: .string)

            let targetLine = targetEmail.map { "echo \"Target account: \($0)\"\n" } ?? ""
            let script = """
            clear
            echo "=== Antigravity Account Switch (Official Flow) ==="
            \(targetLine)echo "1. Inside agy, '/logout' is already copied to your clipboard."
            echo "2. Paste /logout and press Enter to clear the saved session."
            echo "3. Restart agy and sign in with the target Google account."
            echo ""
            agy
            """
            let escaped = script
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            let appleScript = """
            tell application "Terminal"
                activate
                do script "\(escaped)"
            end tell
            """
            if let osascript = NSAppleScript(source: appleScript) {
                var err: NSDictionary?
                osascript.executeAndReturnError(&err)
                if err == nil {
                    return "Terminal opened with agy ('/logout' copied to clipboard)."
                }
            }
            return "Copied '/logout' to clipboard — run 'agy' and enter /logout to switch account."
        }
    }

    // MARK: - Helpers

    private func makeBridgeScript(
        liveOutputPath: String,
        sessionDirPath: String?,
        chainedCommand: String?
    ) -> String {
        let escapedOut = shellSingleQuoted(liveOutputPath)
        let sessionBlock: String
        if let sessionDirPath {
            let escapedSessionDir = shellSingleQuoted(sessionDirPath)
            sessionBlock = """
            SESS_DIR=\(escapedSessionDir)
            mkdir -p "$SESS_DIR" 2>/dev/null || true
            CONV_ID=""
            if command -v jq >/dev/null 2>&1; then
                CONV_ID="$(jq -r '.conversation_id // .session_id // empty' "$TMP_FILE" 2>/dev/null | tr -cd 'A-Za-z0-9_-')"
            elif command -v python3 >/dev/null 2>&1; then
                CONV_ID="$(python3 -c 'import json,re,sys; d=json.load(sys.stdin); print(re.sub(r"[^A-Za-z0-9_-]","",str(d.get("conversation_id") or d.get("session_id") or "")))' < "$TMP_FILE" 2>/dev/null)"
            fi
            [ -n "$CONV_ID" ] || CONV_ID="default"
            SESS_STAGE="$(mktemp "$SESS_DIR/.stage.XXXXXX")" 2>/dev/null || true
            if [ -n "$SESS_STAGE" ]; then
                cp "$TMP_FILE" "$SESS_STAGE" 2>/dev/null && mv -f "$SESS_STAGE" "$SESS_DIR/$CONV_ID.json" 2>/dev/null || rm -f "$SESS_STAGE"
            fi
            find "$SESS_DIR" -maxdepth 1 -name '*.json' -type f -mmin +120 -delete 2>/dev/null || true
            """
        } else {
            sessionBlock = ""
        }

        let chainedBlock: String
        if let chainedCommand, !chainedCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let escapedCmd = shellSingleQuoted(chainedCommand)
            chainedBlock = """
            sh -c \(escapedCmd) < "$TMP_FILE" || true
            """
        } else {
            chainedBlock = ":"
        }

        return """
        #!/bin/sh
        # macdown-hook-v3
        # Managed by macdown. Captures per-session statusLine JSON safely and chains any previous hook.
        LIVE_OUT=\(escapedOut)
        LIVE_DIR="$(dirname "$LIVE_OUT")"
        mkdir -p "$LIVE_DIR" 2>/dev/null || true
        TMP_FILE="$(mktemp "${TMPDIR:-/tmp}/macdown-sl.XXXXXX")" || exit 0
        trap 'rm -f "$TMP_FILE"' EXIT HUP INT TERM
        cat > "$TMP_FILE" 2>/dev/null || true
        if [ -s "$TMP_FILE" ]; then
            STAGE_FILE="$(mktemp "$LIVE_DIR/.stage.XXXXXX")" 2>/dev/null || true
            if [ -n "$STAGE_FILE" ]; then
                cp "$TMP_FILE" "$STAGE_FILE" 2>/dev/null && mv -f "$STAGE_FILE" "$LIVE_OUT" 2>/dev/null || rm -f "$STAGE_FILE"
            fi
            \(sessionBlock)
        fi
        \(chainedBlock)
        exit 0
        """
    }

    private func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private func readJSONObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private func writeJSONObject(_ object: [String: Any], to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys]
        )
        try data.write(to: url, options: .atomic)
    }
}
