import Foundation
import GitLoomCore
import Observation

enum ReviewMode: String, CaseIterable, Identifiable {
    case history = "History"
    case workingTree = "Working Tree"
    case worktrees = "Worktrees"

    var id: Self { self }
}

enum ReviewDetail: String, CaseIterable, Identifiable {
    case diff = "Diff"
    case fileHistory = "File History"
    case branchMap = "Branch Map"
    case activity = "Activity"

    var id: Self { self }
}

enum ReviewStage: String, CaseIterable, Identifiable {
    case staged = "Staged"
    case unstaged = "Unstaged"

    var id: Self { self }
}

enum ReviewLoad<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)
}

struct ReviewPatchRequest: Hashable {
    let repository: RepositoryIdentity
    let session: UUID
    let workingTreeGeneration: UInt64?
    let target: PatchTarget
    let retry: Int
}

struct ReviewHistoryRequest: Hashable {
    let repository: RepositoryIdentity
    let session: UUID
    let generation: UInt64
    let target: HistoryTarget
    let period: ReportingPeriod?
    let retry: Int
}

@MainActor
@Observable
final class ReviewStore {
    let workspace: WorkspaceStore
    var mode: ReviewMode = .history
    var detail: ReviewDetail = .diff
    var query = ""
    var stage: ReviewStage = .unstaged
    var isComparePresented = false

    private var fileSelection: FileSelection?
    private var folderHistory: FolderActivityStat?
    private var historyJump: UUID?
    private var patchRetry = 0
    private var historyRetry = 0
    private var patchResult: (ReviewPatchRequest, ReviewLoad<FilePatch>)?
    private var historyResult: (ReviewHistoryRequest, ReviewLoad<[CommitRecord]>)?

    private let defaults: UserDefaults
    private var pinnedPaths: [String]
    private var worktreeResult: (WorktreeRequest, [WorktreeOverview])?
    private var activeWorktreeScan: UUID?
    private(set) var isLoadingWorktrees = false
    private(set) var worktreeNotice: String?

    init(workspace: WorkspaceStore, defaults: UserDefaults = .standard) {
        self.workspace = workspace
        self.defaults = defaults
        self.pinnedPaths = defaults.stringArray(forKey: Self.pinsKey) ?? []
    }

    var commits: [CommitRecord] {
        guard let records = workspace.snapshot?.commits else { return [] }
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return records }
        return records.filter { commit in
            let fields = [commit.oid, commit.subject, commit.body, commit.authorName, commit.authorEmail]
                + commit.refBadges.map(\.name)
            return terms.allSatisfy { term in
                fields.contains { $0.localizedCaseInsensitiveContains(term) }
            }
        }
    }

    var selectedCommit: CommitRecord? {
        workspace.snapshot?.commits.first { $0.oid == workspace.selectedCommitOID }
    }

    var changedFiles: [ChangedFileStat] {
        guard let diff = workspace.selectedCommitDiff, diff.commitOID == workspace.selectedCommitOID else { return [] }
        return diff.files
    }

    var workingFiles: [WorkingTreeEntry] {
        workspace.snapshot?.workingTree.entries ?? []
    }

    var selectedPath: String? {
        let paths = mode == .workingTree ? workingFiles.map(\.path) : changedFiles.map(\.path)
        if let fileSelection, fileSelection.context == fileContext, paths.contains(fileSelection.path) {
            return fileSelection.path
        }
        return paths.first
    }

    var selectedWorkingFile: WorkingTreeEntry? {
        workingFiles.first { $0.path == selectedPath }
    }

    var availableStages: [ReviewStage] {
        guard let file = selectedWorkingFile else { return [] }
        return ReviewStage.allCases.filter { candidate in
            switch candidate {
            case .staged: file.isStaged && !file.isConflicted
            case .unstaged: file.isUnstaged || file.isUntracked || file.isConflicted
            }
        }
    }

    var activeStage: ReviewStage? {
        availableStages.contains(stage) ? stage : availableStages.first
    }

    func selectCommit(_ oid: String) {
        guard workspace.snapshot?.commits.contains(where: { $0.oid == oid }) == true else { return }
        historyJump = nil
        mode = .history
        if detail != .branchMap { detail = .diff }
        folderHistory = nil
        fileSelection = nil
        workspace.revealCommit(oid)
    }

    func jumpToCommit(_ commit: CommitRecord) async {
        guard let before = workspace.snapshot else { return }
        let jump = UUID()
        historyJump = jump
        if !before.period.containsCommitterDate(commit.committerDate) {
            await workspace.updatePeriod(.trailing(
                days: 7,
                endingOn: commit.committerDate,
                timeZone: before.period.timeZone,
                preset: .custom
            ))
        }
        guard !Task.isCancelled, historyJump == jump, workspace.snapshot?.sessionID == before.sessionID else { return }
        query = ""
        selectCommit(commit.oid)
    }

    func selectFile(_ path: String) {
        guard let context = fileContext else { return }
        fileSelection = FileSelection(context: context, path: path)
        folderHistory = nil
        detail = .diff
    }

    func showFolderHistory(_ folder: FolderActivityStat) {
        folderHistory = folder
        detail = .fileHistory
    }

    func showFileHistory() {
        folderHistory = nil
        detail = .fileHistory
    }

    var historyTitle: String {
        folderHistory?.folderName ?? selectedPath ?? "File History"
    }

    var isFolderHistory: Bool { folderHistory != nil }

    var patchRequest: ReviewPatchRequest? {
        guard let snapshot = workspace.snapshot else { return nil }
        let target: PatchTarget
        let generation: UInt64?
        switch mode {
        case .workingTree:
            guard let entry = selectedWorkingFile, let activeStage else { return nil }
            target = activeStage == .staged ? .staged(entry) : .unstaged(entry)
            generation = snapshot.generation
        case .history:
            guard detail == .diff, let commit = selectedCommit,
                  let file = changedFiles.first(where: { $0.path == selectedPath }) else { return nil }
            target = .commit(commit, file)
            generation = nil
        case .worktrees:
            return nil
        }
        return ReviewPatchRequest(
            repository: snapshot.repository, session: snapshot.sessionID,
            workingTreeGeneration: generation, target: target, retry: patchRetry
        )
    }

    var historyRequest: ReviewHistoryRequest? {
        guard mode == .history, detail == .fileHistory, let snapshot = workspace.snapshot else { return nil }
        let target: HistoryTarget
        let period: ReportingPeriod?
        if let folderHistory {
            target = folderHistory.folderName == "Root files" ? .folderActivityRoot : .folder(folderHistory.folderName)
            period = snapshot.period
        } else if let selectedPath, let selectedCommit {
            target = .fileAtCommit(selectedPath, oid: selectedCommit.oid)
            period = nil
        } else {
            return nil
        }
        return ReviewHistoryRequest(
            repository: snapshot.repository, session: snapshot.sessionID, generation: snapshot.generation,
            target: target, period: period, retry: historyRetry
        )
    }

    var patchState: ReviewLoad<FilePatch> {
        guard let patchResult, patchResult.0 == patchRequest else { return .idle }
        return patchResult.1
    }

    var historyState: ReviewLoad<[CommitRecord]> {
        guard let historyResult, historyResult.0 == historyRequest else { return .idle }
        return historyResult.1
    }

    func loadPatch() async {
        guard let request = patchRequest else { return }
        if case .loaded = patchState { return }
        guard let reader = workspace.gitReader as? any GitReviewing else {
            patchResult = (request, .failed("This repository reader cannot display patches."))
            return
        }
        patchResult = (request, .loading)
        let result: ReviewLoad<FilePatch>
        do {
            result = .loaded(try await reader.patch(for: request.target, in: request.repository))
        } catch {
            result = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled, request == patchRequest else { return }
        patchResult = (request, result)
    }

    func loadHistory() async {
        guard let request = historyRequest else { return }
        if case .loaded = historyState { return }
        guard let reader = workspace.gitReader as? any GitReviewing else {
            historyResult = (request, .failed("This repository reader cannot display path history."))
            return
        }
        historyResult = (request, .loading)
        let result: ReviewLoad<[CommitRecord]>
        do {
            result = .loaded(try await reader.history(for: request.target, in: request.repository, period: request.period))
        } catch {
            result = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled, request == historyRequest else { return }
        historyResult = (request, result)
    }

    func retryPatch() { patchRetry &+= 1 }
    func retryHistory() { historyRetry &+= 1 }

    var refs: [ReviewRef] {
        guard let snapshot = workspace.snapshot else { return [] }
        var options = snapshot.localBranchTips.map { ReviewRef(name: $0.fullRefName, oid: $0.targetOID) }
        options += snapshot.tags.map { ReviewRef(name: $0.fullRefName, oid: $0.targetOID) }
        if let oid = snapshot.head.currentOID {
            options.insert(ReviewRef(name: "HEAD", oid: oid), at: 0)
        }
        if let commit = selectedCommit {
            options.append(ReviewRef(name: commit.shortOID, oid: commit.oid))
        }
        return options
    }

    var hasPinnedWorktrees: Bool { !pinnedPaths.isEmpty }

    var isCurrentRepoPinned: Bool {
        guard let path = workspace.activeRepository?.workingTreePath else { return false }
        return isPinned(path)
    }

    func isPinned(_ path: String) -> Bool {
        pinnedPaths.contains(standardPath(path))
    }

    func toggleCurrentPin() {
        if let path = workspace.activeRepository?.workingTreePath { togglePin(path) }
    }

    func togglePin(_ path: String) {
        let path = standardPath(path)
        if let index = pinnedPaths.firstIndex(of: path) {
            pinnedPaths.remove(at: index)
        } else {
            pinnedPaths.append(path)
        }
        defaults.set(pinnedPaths, forKey: Self.pinsKey)
    }

    var worktreeRequest: WorktreeRequest {
        WorktreeRequest(repository: workspace.activeRepository, session: workspace.snapshot?.sessionID, pins: pinnedPaths)
    }

    var linkedCheckouts: [WorktreeOverview] {
        let request = worktreeRequest
        let current = workspace.snapshot.map { WorktreeOverview.current($0, pinned: isPinned($0.repository.workingTreePath)) }
        if let worktreeResult, worktreeResult.0 == request {
            return worktreeResult.1.map { row in row.isCurrent ? (current ?? row) : row }
        }
        let pins = request.pins.filter { $0 != current?.path }.map { WorktreeOverview.pending($0) }
        return (current.map { [$0] } ?? []) + pins
    }

    func loadWorktrees() async {
        let request = worktreeRequest
        guard let reader = workspace.gitReader as? CLIGitReader else { return }
        let ticket = UUID()
        activeWorktreeScan = ticket
        isLoadingWorktrees = true
        defer {
            if activeWorktreeScan == ticket {
                activeWorktreeScan = nil
                isLoadingWorktrees = false
            }
        }
        let report = await WorktreeOverview.scan(request, with: reader)
        guard !Task.isCancelled, activeWorktreeScan == ticket, worktreeRequest == request else { return }
        worktreeResult = (request, report.rows)
        worktreeNotice = report.notice
    }

    func resetForRepository() {
        mode = .history
        detail = .diff
        query = ""
        stage = .unstaged
        fileSelection = nil
        folderHistory = nil
        historyJump = nil
        patchResult = nil
        historyResult = nil
        isComparePresented = false
        worktreeNotice = nil
    }

    private var fileContext: FileContext? {
        guard let session = workspace.snapshot?.sessionID else { return nil }
        return FileContext(session: session, mode: mode, commit: mode == .history ? workspace.selectedCommitOID : nil)
    }

    private static let pinsKey = "GitLoom.pinnedWorktreePaths"

    private struct FileContext: Equatable {
        let session: UUID
        let mode: ReviewMode
        let commit: String?
    }

    private struct FileSelection {
        let context: FileContext
        let path: String
    }
}
