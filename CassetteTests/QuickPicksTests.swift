// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import Foundation
import SwiftSonic
import Testing
@testable import Cassette

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
private let day: TimeInterval = 24 * 60 * 60

private func song(_ id: String, plays: Int? = nil, daysAgo: Double? = nil) -> Song {
    Song(id: id, title: "Track \(id)", playCount: plays, played: daysAgo.map { now.addingTimeInterval(-$0 * day) })
}

/// Always the same sequence, so a random draw is repeatable.
private struct FixedGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

private extension QuickPick {
    var isRecent: Bool { if case .recent = reason { true } else { false } }
    var isFrequent: Bool { if case .frequent = reason { true } else { false } }
    var isForgotten: Bool { if case .forgotten = reason { true } else { false } }
}

@Suite("Quick Picks — which songs are chosen")
struct QuickPicksSelectorTests {
    private func select(_ songs: [Song], favorites: [Song] = [], seed: UInt64 = 1) -> [QuickPick] {
        var rng = FixedGenerator(state: seed)
        return QuickPicksSelector.select(songs: songs, favorites: favorites, now: now, using: &rng)
    }

    /// Ten recent songs played once, forty older favorites of the play count, four unplayed favorites.
    private var library: (songs: [Song], favorites: [Song]) {
        let recent = (1...10).map { song("r\($0)", plays: 1, daysAgo: Double($0)) }
        let frequent = (1...40).map { song("f\($0)", plays: 100 - $0, daysAgo: 30) }
        let favorites = (1...4).map { song("s\($0)", plays: 3, daysAgo: 200) }
        return (recent + frequent, favorites)
    }

    @Test("A full library gives five recent, five frequent and two forgotten songs")
    func fullLibrary() {
        let picks = select(library.songs, favorites: library.favorites)
        #expect(picks.count == 12)
        #expect(Set(picks.filter(\.isRecent).map(\.id)) == ["r1", "r2", "r3", "r4", "r5"])
        #expect(picks.filter(\.isFrequent).count == 5)
        #expect(picks.filter(\.isForgotten).count == 2)
        #expect(Set(picks.map(\.id)).count == 12)
    }

    @Test("Frequent songs come from the 25 most played")
    func frequentPool() {
        let allowed = Set((1...25).map { "f\($0)" })
        for seed in 1...20 {
            let frequent = select(library.songs, favorites: library.favorites, seed: UInt64(seed)).filter(\.isFrequent)
            #expect(frequent.allSatisfy { allowed.contains($0.id) })
        }
    }

    @Test("A refresh changes the frequent songs")
    func refreshVaries() {
        let draws = (1...10).map { seed in
            Set(select(library.songs, seed: UInt64(seed)).filter(\.isFrequent).map(\.id))
        }
        #expect(Set(draws).count > 1)
    }

    @Test("A favorite played lately is not forgotten; one never played is")
    func forgottenCutoff() {
        let picks = select([], favorites: [
            song("lately", plays: 9, daysAgo: 59),
            song("long-ago", plays: 9, daysAgo: 61),
            song("never"),
        ])
        #expect(Set(picks.filter(\.isForgotten).map(\.id)) == ["long-ago", "never"])
        #expect(picks.first { $0.id == "never" }?.reason == .forgotten(lastPlayed: nil))
    }

    @Test("A song in several lists appears once")
    func noDuplicates() {
        let both = song("both", plays: 50, daysAgo: 1)
        #expect(select([both, both], favorites: [both]).map(\.id) == ["both"])
    }

    @Test("Missing groups are filled with more recent songs")
    func fillsGaps() {
        let picks = select((1...20).map { song("r\($0)", plays: 1, daysAgo: Double($0)) })
        #expect(picks.map(\.id) == (1...12).map { "r\($0)" })
    }

    @Test("A library with no plays and no favorites gives nothing")
    func emptyLibrary() {
        #expect(select([song("a"), song("b")]).isEmpty)
    }

    @Test("Each page of four mixes recent and frequent songs")
    func pagesAreMixed() {
        let picks = select(library.songs, favorites: library.favorites)
        for start in stride(from: 0, to: 12, by: 4) {
            let page = picks[start..<start + 4]
            #expect(page.contains(where: \.isRecent) && page.contains(where: \.isFrequent))
        }
    }
}

@Suite("Quick Picks — loading")
@MainActor
struct QuickPicksViewModelTests {
    private let scope = QuickPicksViewModel.Scope(serverId: UUID(), musicFolderId: nil)

    @Test("Songs are read from the recent and frequent albums, each album once")
    func loadsAlbumsOnce() async {
        let library = QuickPicksLibraryStub()
        library.recent = ["a", "b"]
        library.frequent = ["b", "c"]
        let vm = QuickPicksViewModel(libraryService: library, now: { now })
        await vm.load(scope: scope)
        #expect(library.requestedAlbums.sorted() == ["a", "b", "c"])
        #expect(Set(vm.picks.map(\.id)) == ["song-a", "song-b", "song-c"])
        #expect(!vm.isLoading)
    }

    @Test("Coming back within the hour keeps the picks; later, or on request, they reload")
    func cachesForAnHour() async {
        let library = QuickPicksLibraryStub()
        library.recent = ["a"]
        var clock = now
        let vm = QuickPicksViewModel(libraryService: library, now: { clock })
        await vm.load(scope: scope)
        clock = now.addingTimeInterval(59 * 60)
        await vm.load(scope: scope)
        #expect(library.requestedAlbums.count == 1)
        await vm.load(scope: scope, force: true)
        #expect(library.requestedAlbums.count == 2)
        clock = clock.addingTimeInterval(61 * 60)
        await vm.load(scope: scope)
        #expect(library.requestedAlbums.count == 3)
    }

    @Test("Another server's picks are dropped, even if the new server has none")
    func switchingServerClears() async {
        let library = QuickPicksLibraryStub()
        library.recent = ["a"]
        let vm = QuickPicksViewModel(libraryService: library, now: { now })
        await vm.load(scope: scope)
        library.recent = []
        await vm.load(scope: .init(serverId: UUID(), musicFolderId: nil))
        #expect(vm.picks.isEmpty)
    }

    @Test("A refresh that finds nothing keeps the current picks")
    func failedRefreshKeepsPicks() async {
        let library = QuickPicksLibraryStub()
        library.recent = ["a"]
        let vm = QuickPicksViewModel(libraryService: library, now: { now })
        await vm.load(scope: scope)
        library.recent = []
        await vm.load(scope: scope, force: true)
        #expect(vm.picks.map(\.id) == ["song-a"])
    }
}

/// Each album holds one song. Favorites always fail, which the view model must tolerate.
private final class QuickPicksLibraryStub: LibraryServiceProtocol, @unchecked Sendable {
    struct Unused: Error {}

    private let lock = NSLock()
    private var _requestedAlbums: [String] = []
    var requestedAlbums: [String] { lock.withLock { _requestedAlbums } }
    var recent: [String] = []
    var frequent: [String] = []

    func recentlyPlayedAlbums(size: Int) async throws -> [AlbumID3] { recent.map { album($0) } }
    func mostPlayedAlbums(size: Int) async throws -> [AlbumID3] { frequent.map { album($0) } }
    func album(id: String) async throws -> AlbumID3 {
        lock.withLock { _requestedAlbums.append(id) }
        return album(id, songs: [song("song-\(id)", plays: 1, daysAgo: 1)])
    }
    func getStarred2() async throws -> Starred2 { throw Unused() }

    private func album(_ id: String, songs: [Song]? = nil) -> AlbumID3 {
        AlbumID3(id: id, name: id, songCount: 1, duration: 180, song: songs)
    }

    func coverArtURL(id: String, size: Int?) async -> URL? { nil }
    func streamURL(songId: String) async -> URL? { nil }
    func findArtist(byName name: String) async -> ArtistID3? { nil }
    func scrobble(songId: String, submission: Bool) async {}

    func artists() async throws -> [ArtistIndex] { throw Unused() }
    func artist(id: String) async throws -> ArtistID3 { throw Unused() }
    func fetchAllTracks(forArtistID artistID: String) async throws -> [DisplayableSong] { throw Unused() }
    func playlists() async throws -> [Playlist] { throw Unused() }
    func playlist(id: String) async throws -> PlaylistWithSongs { throw Unused() }
    func search(_ query: String) async throws -> SearchResult3 { throw Unused() }
    func star(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw Unused() }
    func unstar(songIds: [String], albumIds: [String], artistIds: [String]) async throws { throw Unused() }
    func recentlyAddedAlbums(size: Int) async throws -> [AlbumID3] { throw Unused() }
    func allAlbums() async throws -> [AlbumID3] { throw Unused() }
    func allSongs(offset: Int, count: Int) async throws -> [Song] { throw Unused() }
    func randomSongs(size: Int) async throws -> [Song] { throw Unused() }
    func songsByGenre(_ genre: String, count: Int) async throws -> [Song] { throw Unused() }
    func smartShuffleQueue(targetSize: Int) async throws -> [DisplayableSong] { throw Unused() }
    func similarBackfillQueue(targetSize: Int, excludedIds: Set<String>) async throws -> [DisplayableSong] { throw Unused() }
    func savePlayQueue(songIds: [String], currentIndex: Int, positionSeconds: Double) async throws { throw Unused() }
    func getPlayQueue() async throws -> SavedPlayQueue? { throw Unused() }
    func getArtistInfo(forArtistID artistID: String, count: Int) async throws -> ArtistInfo { throw Unused() }
    func getArtistMBID(forArtistID artistID: String) async throws -> String? { throw Unused() }
    func topSongs(artist: String, count: Int) async throws -> [DisplayableSong] { throw Unused() }
    func instantMix(from seed: InstantMixSeed, count: Int) async throws -> [DisplayableSong] { throw Unused() }
}
