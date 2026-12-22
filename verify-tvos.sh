set -euo pipefail
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd -- "$scratch"
xcodebuild -version
xcrun --sdk appletvsimulator --show-sdk-version
xcrun --sdk appletvos --show-sdk-version
cat > PlaylistListPreview.swift <<'SOURCE_END'
#if os(tvOS)
import SwiftUI

/// Local layout prototype only. The view consumes data and emits semantic actions;
/// it has no authentication, downloads, networking, or playback implementation.
struct PlaylistListPreview: View {
    struct Track: Identifiable {
        let id: String
        let title: String
        let artist: String
        let duration: String
        let artwork: Color
    }

    enum Action {
        case playAll, shuffle, select, download, search
        case play(String)
    }

    let title: String
    let subtitle: String
    let tracks: [Track]
    let action: (Action) -> Void

    @FocusState private var focused: Target?

    private enum Target: Hashable { case action(Int), track(String) }
    private let accent = Color(red: 0.72, green: 0.17, blue: 0.21)

    var body: some View {
        HStack(alignment: .top, spacing: 45) {
            sidebar.frame(width: 360, alignment: .leading).focusSection()
            Divider().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("歌曲").font(.title2.weight(.semibold))
                    Spacer()
                    actionButton(4, label: "搜索", icon: "magnifyingglass", event: .search)
                    Text("曲长").foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                }
                .padding(.horizontal, 22)
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(tracks) { track in row(track) }
                    }
                    .padding(6)
                }
            }
            .focusSection()
        }
        .padding(.horizontal, 80)
        .padding(.vertical, 60)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            RoundedRectangle(cornerRadius: 32)
                .fill(accent.gradient)
                .frame(width: 312, height: 312)
                .overlay {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 86, weight: .medium))
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)
            Text(title).font(.largeTitle.bold()).lineLimit(2)
            Text(subtitle).font(.body).foregroundStyle(.secondary).lineLimit(2)
            actionButton(0, label: "播放全部", icon: "play.fill", event: .playAll)
            HStack(spacing: 14) {
                actionButton(1, label: "随机", icon: "shuffle", event: .shuffle)
                actionButton(2, label: "多选", icon: "checkmark.circle", event: .select)
                actionButton(3, label: "下载", icon: "arrow.down.to.line", event: .download)
            }
        }
    }

    private func row(_ track: Track) -> some View {
        let selected = focused == .track(track.id)
        return Button { action(.play(track.id)) } label: {
            HStack(spacing: 25) {
                RoundedRectangle(cornerRadius: 13)
                    .fill(track.artwork.gradient)
                    .frame(width: 80, height: 80)
                    .overlay { Image(systemName: "music.note").foregroundStyle(.white) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(track.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 22)
                Text(track.duration).font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 120, alignment: .trailing)
            }
            .padding(.horizontal, 24)
            .frame(minHeight: 112)
            .contentShape(.rect)
            .background(.primary.opacity(selected ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(selected ? accent : .clear, lineWidth: 4)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .focused($focused, equals: .track(track.id))
        .accessibilityElement(children: .combine)
    }

    private func actionButton(_ id: Int, label: String, icon: String, event: Action) -> some View {
        Button { action(event) } label: {
            if id == 0 {
                Label(label, systemImage: icon).frame(minHeight: 45)
            } else {
                Image(systemName: icon).frame(width: 42, height: 44)
                    .accessibilityLabel(label)
            }
        }
        .buttonStyle(.bordered)
        .tint(id == 0 ? accent : nil)
        .focused($focused, equals: .action(id))
    }
}
#endif
SOURCE_END
cat > ProviderLinkFeature.swift <<'SOURCE_END'
import Foundation

/// Provider-independent state and interfaces. No actual provider calls or credentials.
enum LinkProvider: String, CaseIterable, Hashable, Sendable {
    case qqMusic
    case netEaseCloudMusic
}

/// A link to an approved provider consent page, not a credential. It is displayed by the
/// view but must not be logged, persisted, or shared beyond the user starting this attempt.
struct DeviceConsent: Equatable, Sendable {
    let id: UUID
    let consentURL: URL
    let expiresAt: Date
}

struct AccountSummary: Equatable, Sendable {
    let displayName: String
    let artworkURL: URL?
}

struct LibraryPlaylist: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let kind: Kind

    enum Kind: String, Sendable { case created, saved, liked }
}

struct AuthorizedLibrary: Equatable, Sendable {
    let playlists: [LibraryPlaylist]
}

enum DeviceLinkProgress: Equatable, Sendable {
    case pending
    case declined
    case expired
    case approved(AccountSummary)
}

/// A future adapter must enforce the provider's documented permission and polling rules.
/// Exposes only approved app data; never accepts credentials, session cookies, or secrets.
protocol ApprovedProviderAdapter: Sendable {
    func beginConsent(for provider: LinkProvider) async throws -> DeviceConsent
    func status(for provider: LinkProvider, consentID: UUID) async throws -> DeviceLinkProgress
    func readLibrary(for provider: LinkProvider) async throws -> AuthorizedLibrary
    func disconnect(_ provider: LinkProvider) async throws
}

struct LinkFeatureState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case starting(UUID)
        case waiting(UUID, DeviceConsent)
        case linked(UUID, AccountSummary, AuthorizedLibrary?)
        case declined
        case expired
        case unavailable
    }

    private(set) var phases: [LinkProvider: Phase] = [:]

    func phase(of provider: LinkProvider) -> Phase { phases[provider] ?? .idle }

    mutating func begin(_ provider: LinkProvider, attempt: UUID) {
        phases[provider] = .starting(attempt)
    }

    mutating func show(_ consent: DeviceConsent, for provider: LinkProvider, attempt: UUID, now: Date) {
        guard case let .starting(current) = phase(of: provider), current == attempt else { return }
        guard consent.consentURL.scheme == "https", consent.consentURL.host != nil else {
            phases[provider] = .unavailable
            return
        }
        phases[provider] = consent.expiresAt > now ? .waiting(attempt, consent) : .expired
    }

    mutating func apply(_ result: DeviceLinkProgress, for provider: LinkProvider, attempt: UUID, now: Date) {
        guard case let .waiting(current, consent) = phase(of: provider), current == attempt else { return }
        guard now < consent.expiresAt else {
            phases[provider] = .expired
            return
        }
        switch result {
        case .pending: break
        case .declined: phases[provider] = .declined
        case .expired: phases[provider] = .expired
        case let .approved(summary): phases[provider] = .linked(attempt, summary, nil)
        }
    }

    mutating func showLibrary(_ library: AuthorizedLibrary, for provider: LinkProvider, attempt: UUID) {
        guard case let .linked(current, account, _) = phase(of: provider), current == attempt else { return }
        phases[provider] = .linked(attempt, account, library)
    }

    mutating func cancel(_ provider: LinkProvider) { phases[provider] = .idle }
}
SOURCE_END
cat > ProviderLinkFixtures.swift <<'SOURCE_END'
import Foundation

/// Offline fixtures only; the .invalid URLs never resolve to a service.
struct FixtureProviderAdapter: ApprovedProviderAdapter {
    let epoch: Date
    let expiry: TimeInterval
    let outcome: DeviceLinkProgress
    let library: AuthorizedLibrary

    func beginConsent(for provider: LinkProvider) async throws -> DeviceConsent {
        let url = URL(string: "https://example.invalid/consent")!
        return DeviceConsent(id: UUID(), consentURL: url, expiresAt: epoch.addingTimeInterval(expiry))
    }

    func status(for provider: LinkProvider, consentID: UUID) async throws -> DeviceLinkProgress { outcome }
    func readLibrary(for provider: LinkProvider) async throws -> AuthorizedLibrary { library }
    func disconnect(_ provider: LinkProvider) async throws {}
}
SOURCE_END
cat > ProviderLinkFeatureTests.swift <<'SOURCE_END'
import Foundation
import XCTest

/// Planned XCTest cases; no provider traffic. Place alongside the draft state model in an
/// Xcode test bundle before running; this local environment has no tvOS toolchain.
final class ProviderLinkFeatureTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let example = AccountSummary(displayName: "示例账户", artworkURL: nil)

    func testProfileDoesNotImplyLibraryAccess() {
        var state = LinkFeatureState()
        let first = UUID()
        start(&state, .qqMusic, first)
        state.apply(.approved(example), for: .qqMusic, attempt: first, now: now)
        XCTAssertEqual(state.phase(of: .qqMusic), .linked(first, example, nil))
        XCTAssertEqual(state.phase(of: .netEaseCloudMusic), .idle)
    }

    func testStaleLibraryResultAfterRelinkIsIgnored() {
        var state = LinkFeatureState()
        let first = UUID()
        let next = UUID()
        start(&state, .qqMusic, first)
        state.apply(.approved(example), for: .qqMusic, attempt: first, now: now)
        state.cancel(.qqMusic)
        start(&state, .qqMusic, next)
        state.apply(.approved(example), for: .qqMusic, attempt: next, now: now)
        state.showLibrary(.init(playlists: []), for: .qqMusic, attempt: first)
        XCTAssertEqual(state.phase(of: .qqMusic), .linked(next, example, nil))
    }

    func testExpiredConsentCannotBecomeLinked() {
        var state = LinkFeatureState()
        let first = UUID()
        start(&state, .netEaseCloudMusic, first)
        state.apply(.approved(example), for: .netEaseCloudMusic, attempt: first, now: now.addingTimeInterval(90))
        XCTAssertEqual(state.phase(of: .netEaseCloudMusic), .expired)
    }

    private func start(_ state: inout LinkFeatureState, _ provider: LinkProvider, _ id: UUID) {
        state.begin(provider, attempt: id)
        state.show(
            DeviceConsent(id: id, consentURL: URL(string: "https://example.invalid")!, expiresAt: now.addingTimeInterval(60)),
            for: provider, attempt: id, now: now
        )
    }
}
SOURCE_END
cat > check-tvos.sh <<'SOURCE_END'
#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ $(uname -s) != Darwin ]] || ! command -v xcrun >/dev/null; then
  printf '%s\n' 'Apple Xcode on macOS is required for this tvOS gate. No compilation or tests were run.' >&2
  exit 69
fi
sdk=$(xcrun --sdk appletvsimulator --show-sdk-path)
arch=$(uname -m)
case "$arch" in arm64|x86_64) ;; *) printf 'Unsupported simulator host: %s\n' "$arch" >&2; exit 69 ;; esac
xcrun --sdk appletvsimulator swiftc -typecheck -target "$arch-apple-tvos17.0-simulator" -sdk "$sdk" \
  "$base/PlaylistListPreview.swift" "$base/ProviderLinkFeature.swift" "$base/ProviderLinkFixtures.swift"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/Sources/AntunesLinkCore" "$work/Tests/AntunesLinkCoreTests"
cp -- "$base/ProviderLinkFeature.swift" "$base/ProviderLinkFixtures.swift" "$work/Sources/AntunesLinkCore/"
{
  printf '%s\n' '@testable import AntunesLinkCore'
  cat -- "$base/ProviderLinkFeatureTests.swift"
} > "$work/Tests/AntunesLinkCoreTests/ProviderLinkFeatureTests.swift"
cat > "$work/Package.swift" <<'PM'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "AntunesLinkHarness",
    targets: [
        .target(name: "AntunesLinkCore"),
        .testTarget(name: "AntunesLinkCoreTests", dependencies: ["AntunesLinkCore"])
    ]
)
PM
xcrun swift test --package-path "$work"
printf '%s\n' 'Isolated tvOS source typecheck and macOS fixture tests passed. No app was built, signed or distributed.'
SOURCE_END
bash check-tvos.sh
sources=(PlaylistListPreview.swift ProviderLinkFeature.swift ProviderLinkFixtures.swift)
arch=$(uname -m)
simsdk=$(xcrun --sdk appletvsimulator --show-sdk-path)
devsdk=$(xcrun --sdk appletvos --show-sdk-path)
xcrun --sdk appletvsimulator swiftc -emit-library -module-name AntunesTVFixture -target "$arch-apple-tvos17.0-simulator" -sdk "$simsdk" "${sources[@]}" -o "$scratch/libAntunesTVSimulator.dylib"
xcrun --sdk appletvos swiftc -emit-library -module-name AntunesTVFixture -target arm64-apple-tvos17.0 -sdk "$devsdk" "${sources[@]}" -o "$scratch/libAntunesTVDevice.dylib"
file "$scratch/libAntunesTVSimulator.dylib" "$scratch/libAntunesTVDevice.dylib"
printf '%s\n' 'Standalone simulator and device library compilation passed. No app, IPA, upload, signing workflow or provider calls.'
