// Cassette — Music client for Subsonic/OpenSubsonic servers
// Copyright (C) 2026 Mathieu Dubart
// Licensed under the Mozilla Public License 2.0.
// See LICENSE file in the project root for full license information.

import SwiftUI
import OSLog

/// The home page's Quick Picks: a sideways-scrolling list, four songs to a page.
/// Tapping a song plays it at once and builds an Instant Mix behind it.
struct QuickPicksSection: View {
    /// Empty while the first load is running, which shows placeholders.
    let picks: [QuickPick]

    @Environment(\.appContainer) private var container
    @State private var currentPage: Int?

    private static let rowsPerPage = 4
    /// Leaves the edge of the next page visible, which is what tells the user the list scrolls.
    private static let pageWidthFraction: CGFloat = 0.9
    private static let pageMaximumWidth: CGFloat = 420

    private var pages: [[QuickPick]] {
        stride(from: 0, to: picks.count, by: Self.rowsPerPage).map {
            Array(picks[$0..<min($0 + Self.rowsPerPage, picks.count)])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CassetteSpacing.s) {
            HStack {
                Text("Quick Picks")
                    .font(.cassetteSectionTitle)
                Spacer()
                if !picks.isEmpty {
                    Button("Play All", action: playAll)
                        .font(.cassetteCellSubtitle)
                        .foregroundStyle(Color.cassetteAccent)
                        .buttonStyle(.plain)
                }
            }

            if picks.isEmpty {
                skeleton
            } else {
                carousel
                if pages.count > 1 { pageDots }
            }
        }
    }

    // MARK: - Subviews

    private var carousel: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: CassetteSpacing.m) {
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                    VStack(spacing: 0) {
                        ForEach(page) { QuickPickRow(pick: $0) }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in
                        min(width * Self.pageWidthFraction, Self.pageMaximumWidth)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $currentPage)
        .scrollIndicators(.hidden)
        // The home page insets its content; the list scrolls to the edges of the screen anyway.
        .contentMargins(.horizontal, CassetteSpacing.l, for: .scrollContent)
        .padding(.horizontal, -CassetteSpacing.l)
    }

    private var pageDots: some View {
        HStack(spacing: CassetteSpacing.s) {
            ForEach(pages.indices, id: \.self) { index in
                Circle()
                    .fill(index == (currentPage ?? 0) ? Color.cassetteAccent : Color.secondary.opacity(0.3))
                    .frame(width: CassetteSpacing.s, height: CassetteSpacing.s)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var skeleton: some View {
        VStack(spacing: CassetteSpacing.m) {
            ForEach(0..<Self.rowsPerPage, id: \.self) { _ in
                HStack(spacing: CassetteSpacing.m) {
                    SkeletonBlock(width: QuickPickRow.coverSize, height: QuickPickRow.coverSize)
                    SkeletonBlock(height: CassetteSpacing.l)
                }
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func playAll() {
        let songs = picks.map(\.song)
        Task {
            do {
                try await container?.playerService.play(tracks: songs, startIndex: 0)
            } catch {
                Logger.player.error("[QUICK-PICKS] play all failed: \(error, privacy: .public)")
            }
        }
    }
}

// MARK: - Row

private struct QuickPickRow: View {
    let pick: QuickPick

    static let coverSize: CGFloat = 52
    private static let menuSize: CGFloat = 44

    @Environment(\.appContainer) private var container
    @Environment(\.cassettePlayingAccent) private var playingAccent

    private var song: DisplayableSong { pick.song }
    private var isCurrentTrack: Bool { container?.playerState.currentTrack?.id == song.id }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                startInstantMix(from: .song(id: song.id), using: container, startingWith: song)
            } label: {
                HStack(spacing: CassetteSpacing.m) {
                    CoverArtCard(id: song.coverArtId ?? song.id, size: Self.coverSize)
                    VStack(alignment: .leading, spacing: CassetteSpacing.xs) {
                        Text(song.title)
                            .font(.cassetteCellTitle)
                            .foregroundStyle(isCurrentTrack ? playingAccent : .primary)
                            .lineLimit(1)
                        subtitle
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Instant Mix"))
            .songContextMenu(song: song)

            Menu {
                SongMenuItems(song: song)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: Self.menuSize, height: Self.menuSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("More"))
        }
        .padding(.vertical, CassetteSpacing.xs)
    }

    /// The artist gives way first when space is short, so the reason always stays readable.
    private var subtitle: some View {
        HStack(spacing: CassetteSpacing.xs) {
            if let artist = song.artist {
                Text(artist)
                Text(verbatim: "·")
            }
            Text(verbatim: pick.reason.label())
                .layoutPriority(1)
        }
        .font(.cassetteCaption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
