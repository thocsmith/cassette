// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic

/// One song offered on the home page as a starting point for an Instant Mix, and why it is there.
nonisolated struct QuickPick: Identifiable, Hashable, Sendable {
    nonisolated enum Reason: Hashable, Sendable {
        case recent(lastPlayed: Date)
        case frequent(playCount: Int)
        /// A favorite that has not been played for a while. `nil` means it was never played.
        case forgotten(lastPlayed: Date?)
    }

    let song: DisplayableSong
    let reason: Reason

    var id: String { song.id }
}

extension QuickPick.Reason {
    /// The short explanation shown beside the artist, such as "2 days ago", "64 plays" or "Not since March".
    func label(now: Date = .now) -> String {
        switch self {
        case .recent(let lastPlayed):
            // A clock slightly behind the server's would otherwise read "in 5 seconds".
            let style = Date.RelativeFormatStyle(presentation: .named)
            return min(lastPlayed, now.addingTimeInterval(-1)).formatted(style)
        case .frequent(let playCount):
            return playCount.plural("play", "plays")
        case .forgotten(nil):
            return String(localized: "Never played")
        case .forgotten(let lastPlayed?):
            // A bare month is only clear within the last year.
            let isWithinYear = now.timeIntervalSince(lastPlayed) < 330 * 24 * 60 * 60
            let style = Date.FormatStyle.dateTime.month(isWithinYear ? .wide : .abbreviated)
            let date = lastPlayed.formatted(isWithinYear ? style : style.year())
            return String(localized: "Not since \(date)")
        }
    }
}

/// Chooses the Quick Picks. Pure: the caller fetches the candidates and supplies the clock and the
/// random source, so every rule here can be tested without a server.
nonisolated enum QuickPicksSelector {
    static let recentCount = 5
    static let frequentCount = 5
    static let forgottenCount = 2
    static var total: Int { recentCount + frequentCount + forgottenCount }

    /// The frequent picks are drawn from this many of the most played songs, so the list changes
    /// between refreshes instead of showing the same five forever.
    static let frequentPool = 25
    /// Once is not a habit.
    static let minimumFrequentPlays = 2
    /// How long a favorite goes unplayed before it counts as forgotten.
    static let forgottenAfter: TimeInterval = 60 * 24 * 60 * 60

    /// - Parameters:
    ///   - songs: songs from recently and frequently played albums. Duplicates are fine.
    ///   - favorites: the user's starred songs.
    static func select(
        songs: [Song],
        favorites: [Song],
        now: Date,
        using rng: inout some RandomNumberGenerator
    ) -> [QuickPick] {
        var seen = Set<String>()
        let candidates = (songs + favorites).filter { seen.insert($0.id).inserted }

        let byRecency = candidates
            .compactMap { song in song.played.map { (song: song, played: $0) } }
            .sorted { $0.played > $1.played }
        let byPlayCount = candidates
            .compactMap { song in song.playCount.map { (song: song, count: $0) } }
            .filter { $0.count >= minimumFrequentPlays }
            .sorted { $0.count > $1.count }

        // Forgotten favorites choose first: they are the rarest kind, and a much-played one would
        // otherwise be taken by the frequent picks.
        let cutoff = now.addingTimeInterval(-forgottenAfter)
        let forgotten = favorites
            .filter { ($0.played ?? .distantPast) < cutoff }
            .shuffled(using: &rng)
            .prefix(forgottenCount)
            .map { QuickPick(song: DisplayableSong(from: $0), reason: .forgotten(lastPlayed: $0.played)) }
        var used = Set(forgotten.map(\.id))

        let recent = byRecency
            .filter { !used.contains($0.song.id) }
            .prefix(recentCount)
            .map { QuickPick(song: DisplayableSong(from: $0.song), reason: .recent(lastPlayed: $0.played)) }
        used.formUnion(recent.map(\.id))

        let frequent = byPlayCount
            .filter { !used.contains($0.song.id) }
            .prefix(frequentPool)
            .shuffled(using: &rng)
            .prefix(frequentCount)
            .map { QuickPick(song: DisplayableSong(from: $0.song), reason: .frequent(playCount: $0.count)) }
        used.formUnion(frequent.map(\.id))

        // A small or new library may not fill every group. More recent songs make up the difference.
        let filler = byRecency
            .filter { !used.contains($0.song.id) }
            .prefix(total - recent.count - frequent.count - forgotten.count)
            .map { QuickPick(song: DisplayableSong(from: $0.song), reason: .recent(lastPlayed: $0.played)) }

        return interleave(recent: recent + filler, frequent: frequent, forgotten: forgotten)
    }

    /// Alternates recent and frequent songs and spreads the forgotten ones out, so that each
    /// page of the list shows a mix rather than one kind.
    static func interleave(recent: [QuickPick], frequent: [QuickPick], forgotten: [QuickPick]) -> [QuickPick] {
        var recent = recent[...]
        var frequent = frequent[...]
        var forgotten = forgotten[...]
        var result: [QuickPick] = []
        while !(recent.isEmpty && frequent.isEmpty && forgotten.isEmpty) {
            if let pick = recent.popFirst() { result.append(pick) }
            if let pick = frequent.popFirst() { result.append(pick) }
            // One after every fourth regular song, or at the end when the others run out.
            if result.count % 5 == 4 || (recent.isEmpty && frequent.isEmpty) {
                if let pick = forgotten.popFirst() { result.append(pick) }
            }
        }
        return result
    }
}
