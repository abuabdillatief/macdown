import AppKit
import Foundation

struct TerminalEntry: Identifiable, Equatable {
    let id = UUID()
    let command: String
    let directory: String
    var output: String
    var exitCode: Int32?
    var isRunning: Bool
}

@MainActor
final class QuickTerminalService: ObservableObject {
    @Published var currentDirectory: String
    @Published var entries: [TerminalEntry] = []
    @Published var isRunning: Bool = false
    @Published var commandInput: String = ""
    @Published private(set) var history: [String] = []

    private var historyIndex: Int?
    private var activeProcess: Process?
    private var activeEntryID: UUID?

    private static let pwdSentinel = "__MACDOWN_PWD__="
    private static let maxOutputChars = 32_000

    init() {
        self.currentDirectory = FileManager.default.homeDirectoryForCurrentUser.path
    }

    var shortDirectoryName: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if currentDirectory == home {
            return "~"
        }
        if currentDirectory.hasPrefix(home + "/") {
            return "~" + currentDirectory.dropFirst(home.count)
        }
        return currentDirectory
    }

    func runCurrentCommand() {
        let cmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        commandInput = ""
        run(command: cmd)
    }

    func run(command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isRunning {
            stopRunningCommand()
        }

        if history.last != trimmed {
            history.append(trimmed)
            if history.count > 100 {
                history.removeFirst()
            }
        }
        historyIndex = nil

        let entry = TerminalEntry(
            command: trimmed,
            directory: shortDirectoryName,
            output: "",
            exitCode: nil,
            isRunning: true
        )
        entries.append(entry)
        if entries.count > 30 {
            entries.removeFirst()
        }

        activeEntryID = entry.id
        isRunning = true

        let workingDir = currentDirectory
        let wrappedCommand = """
        \(trimmed)
        __macdown_ec=$?
        printf '\\n\(Self.pwdSentinel)%s\\n' "$PWD"
        exit $__macdown_ec
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", wrappedCommand]
        process.currentDirectoryURL = URL(fileURLWithPath: workingDir)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        activeProcess = process

        let entryID = entry.id
        let readHandle = pipe.fileHandleForReading

        readHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else {
                return
            }
            Task { @MainActor [weak self] in
                self?.appendOutput(chunk, to: entryID)
            }
        }

        process.terminationHandler = { [weak self] proc in
            readHandle.readabilityHandler = nil
            let remaining = readHandle.readDataToEndOfFile()
            let tailText = String(data: remaining, encoding: .utf8) ?? ""
            let code = proc.terminationStatus

            Task { @MainActor [weak self] in
                guard let self else { return }
                if !tailText.isEmpty {
                    self.appendOutput(tailText, to: entryID)
                }
                self.finishEntry(id: entryID, exitCode: code)
            }
        }

        do {
            try process.run()
        } catch {
            appendOutput("Failed to start shell: \(error.localizedDescription)\n", to: entryID)
            finishEntry(id: entryID, exitCode: 1)
        }
    }

    func stopRunningCommand() {
        activeProcess?.terminate()
    }

    func clear() {
        entries.removeAll()
    }

    func copyAllOutput() {
        let text = entries.map { entry in
            let header = "$ \(entry.command)  [\(entry.directory)]"
            return entry.output.isEmpty ? header : "\(header)\n\(entry.output)"
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func navigateHistory(up: Bool) {
        guard !history.isEmpty else { return }
        if up {
            if let idx = historyIndex {
                let next = max(0, idx - 1)
                historyIndex = next
                commandInput = history[next]
            } else {
                historyIndex = history.count - 1
                commandInput = history[history.count - 1]
            }
        } else {
            guard let idx = historyIndex else { return }
            if idx + 1 < history.count {
                let next = idx + 1
                historyIndex = next
                commandInput = history[next]
            } else {
                historyIndex = nil
                commandInput = ""
            }
        }
    }

    private func appendOutput(_ rawChunk: String, to id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let clean = Self.stripANSI(rawChunk)
        var combined = entries[idx].output + clean
        if combined.count > Self.maxOutputChars {
            combined = "…(truncated)\n" + String(combined.suffix(Self.maxOutputChars))
        }
        entries[idx].output = combined
    }

    private func finishEntry(id: UUID, exitCode: Int32) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            var text = entries[idx].output
            if let range = text.range(of: Self.pwdSentinel, options: .backwards) {
                let afterSentinel = text[range.upperBound...]
                let pwdLine = afterSentinel.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let cleanedPwd = pwdLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanedPwd.isEmpty, FileManager.default.fileExists(atPath: cleanedPwd) {
                    currentDirectory = cleanedPwd
                }
                let startTrim = text[..<range.lowerBound]
                text = String(startTrim).trimmingCharacters(in: .newlines)
            }
            entries[idx].output = text
            entries[idx].exitCode = exitCode
            entries[idx].isRunning = false
        }
        if activeEntryID == id {
            activeProcess = nil
            activeEntryID = nil
            isRunning = false
        }
    }

    nonisolated static func stripANSI(_ text: String) -> String {
        // Strips CSI (\e[...X) and OSC (\e]...BEL/ST) escape sequences cleanly.
        let pattern = #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#
        return text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
    }
}
