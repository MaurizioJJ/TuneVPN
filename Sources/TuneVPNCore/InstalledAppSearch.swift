import Foundation

public enum InstalledAppSearch {
    public static func results(for query: String, in applications: [InstalledApp]) -> [InstalledApp] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return applications }
        return applications.filter { $0.name.localizedCaseInsensitiveContains(normalizedQuery) }
    }

    public static func shouldRevealResults(for query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func uniqueSubmittedResult(for query: String, in applications: [InstalledApp]) -> InstalledApp? {
        guard shouldRevealResults(for: query) else { return nil }
        let matches = results(for: query, in: applications)
        guard matches.count == 1 else { return nil }
        return matches[0]
    }
}
