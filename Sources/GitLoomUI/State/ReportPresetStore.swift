import Foundation
import GitLoomCore

enum BuiltInReportPreset: String, CaseIterable {
    case full = "Full Report"
    case summaryOnly = "Summary Only"
    case externalSummary = "External Summary"

    var options: ReportVisibilityOptions {
        switch self {
        case .full: ReportVisibilityOptions()
        case .summaryOnly: ReportVisibilityOptions(summaryOnlyPrivacyMode: true)
        case .externalSummary: .externalSummary
        }
    }
}

struct SavedReportPreset: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let options: ReportVisibilityOptions
}

@MainActor
struct ReportPresetStore {
    private static let key = "GitLoom.reportPresets.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> [SavedReportPreset] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([SavedReportPreset].self, from: data)) ?? []
    }

    func save(name: String, options: ReportVisibilityOptions) throws -> SavedReportPreset {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw PresetError.emptyName }

        let presets = load()
        let existingNames = BuiltInReportPreset.allCases.map(\.rawValue) + presets.map(\.name)
        guard !existingNames.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw PresetError.duplicateName
        }

        let preset = SavedReportPreset(id: UUID(), name: name, options: options)
        try persist(presets + [preset])
        return preset
    }

    func remove(id: UUID) throws {
        try persist(load().filter { $0.id != id })
    }

    private func persist(_ presets: [SavedReportPreset]) throws {
        defaults.set(try JSONEncoder().encode(presets), forKey: Self.key)
    }

    private enum PresetError: LocalizedError {
        case emptyName
        case duplicateName

        var errorDescription: String? {
            switch self {
            case .emptyName: "Enter a name for the preset."
            case .duplicateName: "Choose a name that is different from your existing presets."
            }
        }
    }
}
