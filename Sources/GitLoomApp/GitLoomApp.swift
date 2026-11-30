import AppKit
import Darwin
import Foundation
import GitLoomCore
import GitLoomUI
import SwiftUI

@main
struct GitLoomAppEntry {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())

        if args.contains("--benchmark-scale") {
            Task.detached {
                let exitCode = await CLIRunner.runScaleBenchmark()
                exit(exitCode)
            }
            dispatchMain()
        }

        if args.contains("--export-pdf") {
            Task.detached {
                let exitCode = await CLIRunner.runExportPDF(arguments: args)
                exit(exitCode)
            }
            dispatchMain()
        }

        GitLoomDesktopApp.launchPath = CLIRunner.parseValue(after: "--open", in: args)
        GitLoomDesktopApp.verifyOpenPath = CLIRunner.parseValue(after: "--verify-gui-open", in: args)
        GitLoomDesktopApp.verifyOutputPath = CLIRunner.parseValue(after: "--verify-output", in: args)
        GitLoomDesktopApp.main()
    }
}

// MARK: - Native macOS SwiftUI App

private final class GitLoomAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

private struct GitLoomDesktopApp: App {
    @NSApplicationDelegateAdaptor(GitLoomAppDelegate.self) private var appDelegate
    @MainActor static var launchPath: String?
    @MainActor static var verifyOpenPath: String?
    @MainActor static var verifyOutputPath: String?
    @State private var store: WorkspaceStore
    @State private var showsStartupSplash = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.gitLoomReviewCommands) private var reviewCommands

    init() {
        let gitReader = CLIGitReader()
        let monitor = RepositoryMonitor()
        let layoutEngine = GraphLayoutEngine()
        let reportService = PDFReportService()
        _store = State(
            initialValue: WorkspaceStore(
                gitReader: gitReader,
                monitor: monitor,
                layoutEngine: layoutEngine,
                reportService: reportService
            )
        )
    }

    var body: some Scene {
        WindowGroup("GitLoom") {
            MainWorkspaceView(store: store)
                .accessibilityHidden(showsStartupSplash)
                .allowsHitTesting(!showsStartupSplash)
                .overlay {
                    if showsStartupSplash {
                        GitLoomStartupSplash()
                            .transition(.opacity)
                    }
                }
                .preferredColorScheme(.light)
                .task {
                    guard showsStartupSplash else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(1000))
                    } catch {
                        return
                    }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.20)) {
                        showsStartupSplash = false
                    }
                }
                .task {
                    if let verifyPath = Self.verifyOpenPath {
                        let outPath = Self.verifyOutputPath
                        Self.verifyOpenPath = nil
                        Self.verifyOutputPath = nil
                        await store.openRepository(at: URL(fileURLWithPath: verifyPath))
                        if let outPath {
                            let result: [String: Any] = [
                                "loaded": store.snapshot != nil,
                                "repository": store.snapshot?.repository.displayName ?? "",
                                "commitsInRangeCount": store.snapshot?.commitsInRangeCount ?? 0,
                                "error": store.lastError?.errorDescription ?? ""
                            ]
                            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
                                try? data.write(to: URL(fileURLWithPath: outPath))
                            }
                        }
                        NSApp.terminate(nil)
                    } else if let launchPath = Self.launchPath {
                        Self.launchPath = nil
                        await store.openRepository(at: URL(fileURLWithPath: launchPath))
                    }
                }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About GitLoom") { openWindow(id: "about-gitloom") }
            }

            CommandGroup(replacing: .newItem) {
                Button("Open Repository…") {
                    presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Divider()

                Button("Export PDF Report…") {
                    store.openExportSheet()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.snapshot == nil)
            }

            CommandMenu("Repository") {
                Button("Refresh Now") {
                    Task { await store.refreshNow() }
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(store.activeRepository == nil)

                Divider()

                Button("Last 7 Days") {
                    Task { await store.selectPreset(.sevenDays) }
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Last 14 Days") {
                    Task { await store.selectPreset(.fourteenDays) }
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Last 30 Days") {
                    Task { await store.selectPreset(.thirtyDays) }
                }
                .keyboardShortcut("3", modifiers: [.command])
            }

            CommandMenu("Navigate") {
                Button("Find Commits…") { reviewCommands?.find() }
                    .keyboardShortcut("f", modifiers: [.command])
                    .disabled(reviewCommands == nil || store.activeExportDraft != nil)

                Divider()

                Button("Previous Commit") {
                    if let reviewCommands { reviewCommands.previous() } else { store.selectPreviousCommit() }
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])
                .disabled(store.snapshot == nil || store.activeExportDraft != nil)

                Button("Next Commit") {
                    if let reviewCommands { reviewCommands.next() } else { store.selectNextCommit() }
                }
                .keyboardShortcut(.downArrow, modifiers: [.command])
                .disabled(store.snapshot == nil || store.activeExportDraft != nil)

                Button("Jump to HEAD") {
                    if let reviewCommands { reviewCommands.head() } else { store.selectHeadCommit() }
                }
                .keyboardShortcut("h", modifiers: [.command])
                .disabled(store.snapshot == nil || store.activeExportDraft != nil)
            }
        }

        Window("About GitLoom", id: "about-gitloom") {
            AboutGitLoomView()
                .preferredColorScheme(.light)
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultPosition(.center)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .commandsRemoved()
    }

    @MainActor
    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Repository"
        panel.message = "Choose a local Git repository or linked worktree folder."

        if panel.runModal() == .OK, let url = panel.url {
            Task { await store.openRepository(at: url) }
        }
    }
}

// MARK: - Non-Interactive CLI Verification & Benchmark Modes

private enum CLIRunner {
    static func parseValue(after flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    static func runExportPDF(arguments args: [String]) async -> Int32 {
        guard let repoPath = parseValue(after: "--export-pdf", in: args),
              let outputPath = parseValue(after: "--output", in: args) else {
            fputs("Usage: GitLoom --export-pdf <repoPath> --output <pdfPath> [--summary-only] [--start YYYY-MM-DD --end YYYY-MM-DD --tz <IANA>]\n", stderr)
            return 2
        }

        let summaryOnly = args.contains("--summary-only")
        let timeZone: TimeZone
        if let tzId = parseValue(after: "--tz", in: args), let parsed = TimeZone(identifier: tzId) {
            timeZone = parsed
        } else {
            timeZone = .current
        }

        let period: ReportingPeriod
        if let startStr = parseValue(after: "--start", in: args),
           let endStr = parseValue(after: "--end", in: args),
           let startParts = parseCalendarDate(startStr),
           let endParts = parseCalendarDate(endStr) {
            period = ReportingPeriod(
                startYear: startParts.year,
                startMonth: startParts.month,
                startDay: startParts.day,
                endYear: endParts.year,
                endMonth: endParts.month,
                endDay: endParts.day,
                timeZone: timeZone,
                preset: .custom
            )
        } else {
            period = ReportingPeriod.trailing(days: 7, endingOn: Date(), timeZone: timeZone, preset: .sevenDays)
        }

        do {
            let reader = CLIGitReader()
            let repoURL = URL(fileURLWithPath: repoPath)
            let repo = try await reader.resolveRepository(at: repoURL)
            let snapshot = try await reader.buildSnapshot(
                for: repo,
                sessionID: UUID(),
                generation: 1,
                period: period,
                selectedCommitOID: nil,
                maxFullStatCommits: nil
            )

            let layoutEngine = GraphLayoutEngine()
            let fullGraph = layoutEngine.layout(
                commits: snapshot.commits,
                head: snapshot.head,
                pageIndex: 0,
                pageSize: max(1, snapshot.commits.count)
            )
            let selectedCommitOID = snapshot.head.currentOID ?? snapshot.commits.first?.oid
            let options = ReportVisibilityOptions(summaryOnlyPrivacyMode: summaryOnly)
            let service = PDFReportService()
            let payload = service.buildPayload(
                from: snapshot,
                graphNodes: fullGraph.nodes,
                selectedCommitOID: selectedCommitOID,
                options: options
            )
            let pdfData = try service.renderPDF(from: payload)
            let outputURL = URL(fileURLWithPath: outputPath)
            try service.exportPDF(pdfData, to: outputURL)

            let summary: [String: Any] = [
                "status": "ok",
                "repository": payload.repositoryDisplayName,
                "periodLabel": payload.periodLabel,
                "summaryOnlyPrivacyMode": summaryOnly,
                "commitsInRangeCount": snapshot.commitsInRangeCount,
                "localBranchTipsInRangeCount": snapshot.localBranchTipsInRangeCount,
                "mergesInRangeCount": snapshot.mergesInRangeCount,
                "pendingPathsCount": snapshot.workingTree.pendingPathsCount,
                "totalFolderChangedLines": snapshot.totalFolderChangedLines,
                "totalFolderAdditions": snapshot.totalFolderAdditions,
                "totalFolderDeletions": snapshot.totalFolderDeletions,
                "headSummary": snapshot.head.summaryLabel,
                "pdfBytes": pdfData.count,
                "outputPath": outputURL.path
            ]
            if let jsonData = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]),
               let jsonText = String(data: jsonData, encoding: .utf8) {
                print(jsonText)
            }
            return 0
        } catch {
            fputs("Export failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func runScaleBenchmark() async -> Int32 {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitLoom-ScaleBenchmark-\(UUID().uuidString)", isDirectory: true)
        let repoDir = tempRoot.appendingPathComponent("scale-repo", isDirectory: true)

        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        do {
            try createScaleBenchmarkRepo(at: repoDir, commitCount: 1500)

            let reader = CLIGitReader()
            let layoutEngine = GraphLayoutEngine()
            let period = ReportingPeriod(
                startYear: 2026, startMonth: 10, startDay: 1,
                endYear: 2026, endMonth: 12, endDay: 31,
                timeZone: TimeZone(secondsFromGMT: 0)!,
                preset: .custom
            )

            let coldStart = ContinuousClock.now
            let identity = try await reader.resolveRepository(at: repoDir)
            let coldSnapshot = try await reader.buildSnapshot(
                for: identity,
                sessionID: UUID(),
                generation: 1,
                period: period,
                selectedCommitOID: nil,
                maxFullStatCommits: nil
            )
            let coldPage = layoutEngine.layout(
                commits: coldSnapshot.commits,
                head: coldSnapshot.head,
                pageIndex: 0,
                pageSize: 100
            )
            let coldDuration = coldStart.duration(to: .now)

            // Add one external commit on main and measure incremental refresh latency (leveraging CommitStatsCache).
            try addIncrementalCommit(in: repoDir)

            let refreshStart = ContinuousClock.now
            let refreshSnapshot = try await reader.buildSnapshot(
                for: identity,
                sessionID: UUID(),
                generation: 2,
                period: period,
                selectedCommitOID: coldSnapshot.head.currentOID,
                maxFullStatCommits: nil
            )
            let refreshPage = layoutEngine.layout(
                commits: refreshSnapshot.commits,
                head: refreshSnapshot.head,
                pageIndex: 0,
                pageSize: 100
            )
            let refreshDuration = refreshStart.duration(to: .now)

            let coldMs = durationMilliseconds(coldDuration)
            let refreshMs = durationMilliseconds(refreshDuration)
            let rssMB = currentResidentMemoryMB()

            let withinBudget = coldMs < 500.0 && refreshMs < 250.0 && rssMB < 150.0
            let report: [String: Any] = [
                "benchmark": "GL-10",
                "commitCountCold": coldSnapshot.commitsInRangeCount,
                "commitCountRefresh": refreshSnapshot.commitsInRangeCount,
                "firstPageNodeCount": coldPage.nodes.count,
                "refreshFirstPageNodeCount": refreshPage.nodes.count,
                "coldLatencyMs": (coldMs * 100).rounded() / 100,
                "refreshLatencyMs": (refreshMs * 100).rounded() / 100,
                "residentMemoryMB": (rssMB * 100).rounded() / 100,
                "budgets": [
                    "coldLatencyMsMax": 500,
                    "refreshLatencyMsMax": 250,
                    "residentMemoryMBMax": 150
                ],
                "passed": withinBudget
            ]
            if let jsonData = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
               let jsonText = String(data: jsonData, encoding: .utf8) {
                print(jsonText)
            }
            return withinBudget ? 0 : 1
        } catch {
            fputs("Scale benchmark failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func parseCalendarDate(_ raw: String) -> (year: Int, month: Int, day: Int)? {
        let parts = raw.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else { return nil }
        return (year, month, day)
    }

    private static func durationMilliseconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1e15
    }

    private static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    private static func createScaleBenchmarkRepo(at repoDir: URL, commitCount: Int) throws {
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        try runGit(in: repoDir, args: ["init", "-b", "main"])
        try runGit(in: repoDir, args: ["config", "user.name", "Scale Tester"])
        try runGit(in: repoDir, args: ["config", "user.email", "scale@gitloom.local"])

        let folders = ["Core", "App", "Tests", "Docs", "Networking", "Storage", "Graph", "Reporting"]
        let branches = ["refs/heads/main", "refs/heads/feat/perf", "refs/heads/feat/ui", "refs/heads/feat/export", "refs/heads/fix/parser", "refs/heads/release/v1"]
        let baseTimestamp = 1_795_000_000 // Nov 2026 UTC

        var stream = Data()
        func appendLine(_ line: String) {
            stream.append(contentsOf: line.utf8)
            stream.append(0x0A)
        }

        // Seed 200 files across 8 folders in commit 1
        appendLine("commit refs/heads/main")
        appendLine("mark :1")
        appendLine("author Scale Tester <scale@gitloom.local> \(baseTimestamp) +0000")
        appendLine("committer Scale Tester <scale@gitloom.local> \(baseTimestamp) +0000")
        let seedMsg = "Initial 200-file repository seed"
        appendLine("data \(seedMsg.utf8.count)")
        appendLine(seedMsg)
        for fileIndex in 0..<200 {
            let folder = folders[fileIndex % folders.count]
            let content = "let module\(fileIndex) = \(fileIndex)\nlet version = 1\n"
            appendLine("M 100644 inline \(folder)/Module\(fileIndex).swift")
            appendLine("data \(content.utf8.count)")
            stream.append(contentsOf: content.utf8)
            appendLine("")
        }
        appendLine("")

        var branchLastMark: [String: Int] = ["refs/heads/main": 1]
        for idx in 2...commitCount {
            let branch = branches[idx % branches.count]
            let ts = baseTimestamp + idx * 120
            let mark = idx
            appendLine("commit \(branch)")
            appendLine("mark :\(mark)")
            appendLine("author Scale Tester <scale@gitloom.local> \(ts) +0000")
            appendLine("committer Scale Tester <scale@gitloom.local> \(ts) +0000")
            let msg = "Scale commit #\(idx) on \(branch)"
            appendLine("data \(msg.utf8.count)")
            appendLine(msg)
            if let prev = branchLastMark[branch] {
                appendLine("from :\(prev)")
            } else {
                appendLine("from :1")
            }
            if idx % 35 == 0, branch == "refs/heads/main" {
                let featureBranch = branches[((idx / 35) % (branches.count - 1)) + 1]
                if let featureMark = branchLastMark[featureBranch], featureMark != branchLastMark[branch] {
                    appendLine("merge :\(featureMark)")
                }
            }
            let fileIndex = idx % 200
            let folder = folders[fileIndex % folders.count]
            let content = "let module\(fileIndex) = \(idx)\nlet revision = \(idx)\nlet active = true\n"
            appendLine("M 100644 inline \(folder)/Module\(fileIndex).swift")
            appendLine("data \(content.utf8.count)")
            stream.append(contentsOf: content.utf8)
            appendLine("")
            appendLine("")
            branchLastMark[branch] = mark
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = repoDir
        process.arguments = ["fast-import", "--quiet"]
        let stdinPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardError = stderrPipe
        try process.run()
        let stderrBox = LockedDataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        stdinPipe.fileHandleForWriting.write(stream)
        try stdinPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        if process.terminationStatus != 0 {
            let err = String(data: stderrBox.data, encoding: .utf8) ?? ""
            throw NSError(domain: "GitLoomBenchmark", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: err])
        }

        try runGit(in: repoDir, args: ["checkout", "-f", "main"])
    }

    private static func addIncrementalCommit(in repoDir: URL) throws {
        let targetFile = repoDir.appendingPathComponent("Core/Module0.swift")
        try "let module0 = 9999\nlet incremental = true\n".write(to: targetFile, atomically: true, encoding: .utf8)
        try runGit(in: repoDir, args: ["add", "Core/Module0.swift"])
        try runGit(
            in: repoDir,
            args: ["commit", "-m", "Incremental benchmark update"],
            env: [
                "GIT_AUTHOR_DATE": "2026-11-29T12:00:00Z",
                "GIT_COMMITTER_DATE": "2026-11-29T12:00:00Z"
            ]
        )
    }

    private static func runGit(in repoDir: URL, args: [String], env: [String: String] = [:]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = repoDir
        process.arguments = args
        var mergedEnv = ProcessInfo.processInfo.environment
        for (k, v) in env { mergedEnv[k] = v }
        process.environment = mergedEnv
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = outPipe
        try process.run()
        let errBox = LockedDataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            _ = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        if process.terminationStatus != 0 {
            let err = String(data: errBox.data, encoding: .utf8) ?? ""
            throw NSError(domain: "GitLoomBenchmark", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: err])
        }
    }

    private final class LockedDataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = Data()
        var data: Data {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }
}
