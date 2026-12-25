// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import Observation
import OSLog
import SwiftSonic

/// Loads the home page's Quick Picks.
///
/// Subsonic has no endpoint that lists recently or frequently played songs, only albums. So this
/// reads the songs of those albums, which carry their own play date and count, and ranks them.
/// For recent songs that is exact: the newest plays can only be on the most recently played albums.
/// For frequent songs it is an approximation, because a much-played song on an otherwise unplayed
/// album can be missed.
@Observable
@MainActor
final class QuickPicksViewModel {
    /// What the current picks were loaded for. A different server or library makes them wrong.
    struct Scope: Hashable {
        let serverId: UUID
        let musicFolderId: String?
    }

    private(set) var picks: [QuickPick] = []
    private(set) var isLoading = false

    static let recentAlbumCount = 10
    static let frequentAlbumCount = 20
    static let maxConcurrentRequests = 5
    /// Coming back to the home page keeps the same picks for this long, so that the list does not
    /// reshuffle under the user's finger.
    static let lifetime: TimeInterval = 60 * 60

    private let libraryService: any LibraryServiceProtocol
    private let now: () -> Date
    private var loadedScope: Scope?
    private var loadedAt: Date?

    init(libraryService: any LibraryServiceProtocol, now: @escaping () -> Date = { Date() }) {
        self.libraryService = libraryService
        self.now = now
    }

    func load(scope: Scope, force: Bool = false) async {
        if loadedScope != scope {
            picks = []
        } else if !force, !picks.isEmpty, let loadedAt, now().timeIntervalSince(loadedAt) < Self.lifetime {
            return
        }

        isLoading = true
        defer { isLoading = false }

        // Each source is optional: a server that fails one of them still gets a shorter list.
        async let recent = try? libraryService.recentlyPlayedAlbums(size: Self.recentAlbumCount)
        async let frequent = try? libraryService.mostPlayedAlbums(size: Self.frequentAlbumCount)
        async let starred = try? libraryService.getStarred2()
        let albums = (await recent ?? []) + (await frequent ?? [])
        let favorites = await starred?.song ?? []

        var seen = Set<String>()
        let albumIds = albums.map(\.id).filter { seen.insert($0).inserted }
        let songs = await Self.songs(inAlbums: albumIds, from: libraryService)

        // The view cancels this when the server or library changes; a late answer must not win.
        guard !Task.isCancelled else { return }

        var rng = SystemRandomNumberGenerator()
        let selected = QuickPicksSelector.select(songs: songs, favorites: favorites, now: now(), using: &rng)
        Logger.library.info("[QUICK-PICKS] \(selected.count, privacy: .public) picks from \(songs.count, privacy: .public) album songs and \(favorites.count, privacy: .public) favorites")

        // Keep the old list if a refresh came back with nothing, for example on a dropped connection.
        if !selected.isEmpty { picks = selected }
        loadedScope = scope
        loadedAt = now()
    }

    /// Bounded, because the server is often a small home machine.
    private static func songs(inAlbums ids: [String], from library: any LibraryServiceProtocol) async -> [Song] {
        await withTaskGroup(of: [Song].self) { group in
            var remaining = ids[...]
            for id in remaining.prefix(maxConcurrentRequests) {
                group.addTask { (try? await library.album(id: id))?.song ?? [] }
            }
            remaining = remaining.dropFirst(maxConcurrentRequests)

            var songs: [Song] = []
            while let batch = await group.next() {
                songs += batch
                if let id = remaining.popFirst() {
                    group.addTask { (try? await library.album(id: id))?.song ?? [] }
                }
            }
            return songs
        }
    }
}
