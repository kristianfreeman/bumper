#if os(macOS)
@testable import AppFeatures
import AppCore
import DesignSystem
import Foundation
@testable import JellyfinAPI
import JellyfinMocks
import SwiftUI
import Synchronization
import Testing

extension OnScreen {
    /// Combinatorial Screen × Fault × Payload explorer: mounts Bumper's real
    /// screens across every backend failure mode and payload mutation and
    /// asserts universal invariants (no crashes, no infinite loading, no
    /// dead-end errors, clean failover, resilient JSON decoding).
    @Suite("Screen matrix")
    struct ScreenMatrix {
        enum ScreenKind: String, CaseIterable, Sendable {
            case home, library, collection, itemDetail, person, search, music, audiobooks, settings, profile, queue
        }

        enum FaultMode: String, CaseIterable, Sendable {
            case lanHealthy
            case lanDeadRemoteAlive
            case offline
            case unauthorized401
            case htmlProxy502
            case emptyCatalog
            case mutatedPayload
        }

        @MainActor
        private func mount(_ kind: ScreenKind, mode: FaultMode, size: CGSize = Screen.wide) async throws -> (Screen, String) {
            await ContentCache.shared.removeAll()
            var deviceId = ""
            let screen = Screen([], size: size) { app in
                let _ = {
                    deviceId = app.accounts.baseDeviceId
                    switch mode {
                    case .lanHealthy:
                        break
                    case .lanDeadRemoteAlive:
                        MockJellyfinProtocol.faultsByDeviceId.withLock {
                            $0[deviceId] = { req in req.url?.host == MockJellyfinProtocol.host ? .offline : nil }
                        }
                        if let id = app.session?.server.id {
                            app.accounts.mergeAddress(MockJellyfinProtocol.remoteBaseURL, for: id, makeActive: false)
                        }
                    case .offline:
                        MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .offline } }
                    case .unauthorized401:
                        MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .unauthorized } }
                    case .htmlProxy502:
                        MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .htmlProxyError(502) } }
                    case .emptyCatalog:
                        MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .emptyCatalog } }
                    case .mutatedPayload:
                        MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = { _ in .mutatedPayload } }
                    }
                }()
                screenBody(kind, app: app)
            }
            return (screen, deviceId)
        }

        @MainActor @ViewBuilder
        private func screenBody(_ kind: ScreenKind, app: AppModel) -> some View {
            switch kind {
            case .home:
                RoutedStack { HomeView() }
            case .library:
                let lib = makeLibrary(id: MockCatalog.moviesViewId, name: "Movies", type: "movies")
                RoutedStack { LibraryView(library: lib) }
            case .collection:
                let spec = GridSpec(title: "All Movies", query: ItemQuery(parentId: MockCatalog.moviesViewId, includeItemTypes: [.movie]), library: "Movies")
                RoutedStack { CollectionPage(spec: spec) }
            case .itemDetail:
                RoutedStack { ItemDetailView(item: BaseItem(id: "movie-0001", name: "Sample Movie", kind: .movie)) }
            case .person:
                RoutedStack { PersonPage(person: Person(id: "person-a01", name: "Sample Actor")) }
            case .search:
                RoutedStack { SearchView() }
            case .music:
                let lib = makeLibrary(id: MockMusic.viewId, name: "Music", type: "music")
                RoutedStack { MusicLibraryView(library: lib) }
            case .audiobooks:
                let lib = makeLibrary(id: MockBooks.viewId, name: "Audiobooks", type: "books")
                RoutedStack { AudiobookLibraryView(libraries: [lib]) }
            case .settings:
                RoutedStack { SettingsView() }
            case .profile:
                RoutedStack { ProfileView() }
            case .queue:
                RoutedStack { QueuePage() }
            }
        }

        private func makeLibrary(id: String, name: String, type: String) -> BaseItem {
            var item = BaseItem(id: id, name: name, kind: .collectionFolder)
            item.collectionType = type
            return item
        }

        /// Universal invariants across every Screen × Fault combination:
        /// 1. Screen settles cleanly without hanging or crashing.
        /// 2. Screen never stays blank (always renders meaningful UI text or controls).
        /// 3. Offline / 401 / 502 never misreport as "Your Libraries Are Empty".
        /// 4. Every rendered error screen provides an actionable recovery button.
        @Test func everyScreenSettlesCleanlyAcrossAllFaultModes() async throws {
            let modes: [FaultMode] = [.lanHealthy, .offline, .unauthorized401, .htmlProxy502, .emptyCatalog, .mutatedPayload]
            for kind in ScreenKind.allCases {
                for mode in modes {
                    let (screen, deviceId) = try await mount(kind, mode: mode)
                    defer {
                        if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
                    }
                    try await screen.settle(quiet: .milliseconds(80), timeout: .seconds(3))

                    let els = screen.elements
                    let visibleTexts = els.map(\.text).filter { !$0.isEmpty }
                    #expect(!visibleTexts.isEmpty, "\(kind.rawValue) × \(mode.rawValue) rendered completely blank")

                    // Hard invariant: network/auth/proxy errors must never lie and claim the library/person/collection is empty.
                    if mode == .offline || mode == .unauthorized401 || mode == .htmlProxy502 {
                        #expect(screen.text("Your Libraries Are Empty") == nil,
                                "\(kind.rawValue) × \(mode.rawValue) falsely showed 'Your Libraries Are Empty'")
                        #expect(screen.text("Nothing Here Yet") == nil,
                                "\(kind.rawValue) × \(mode.rawValue) falsely showed 'Nothing Here Yet'")
                        #expect(screen.text("Nothing Matches") == nil,
                                "\(kind.rawValue) × \(mode.rawValue) falsely showed 'Nothing Matches'")
                        #expect(screen.text("Nothing in Music yet.") == nil,
                                "\(kind.rawValue) × \(mode.rawValue) falsely showed 'Nothing in Music yet.'")

                        // Data-backed screens must expose a recovery button when failing to load.
                        if [.home, .collection, .person, .music, .audiobooks].contains(kind) {
                            let buttons = els.filter { $0.role == "AXButton" }
                            #expect(!buttons.isEmpty, "\(kind.rawValue) × \(mode.rawValue) has ZERO recovery buttons on failure")
                        }
                    }

                    // Hard invariant: any error title rendered on screen must include at least one button.
                    let hasErrorTitle = visibleTexts.contains {
                        $0.hasPrefix("Can’t ") || $0.hasPrefix("Can't ") || $0 == "Session Expired" || $0.hasPrefix("Couldn’t ")
                    }
                    if hasErrorTitle {
                        let buttons = els.filter { $0.role == "AXButton" }
                        #expect(!buttons.isEmpty, "\(kind.rawValue) × \(mode.rawValue) showed an error screen with ZERO recovery buttons")
                    }

                    // Home-specific strong invariants per fault mode.
                    if kind == .home {
                        switch mode {
                        case .offline, .htmlProxy502:
                            #expect(screen.element("home.addAddress") != nil, "Home × \(mode.rawValue) missing Add/Change Address recovery")
                        case .unauthorized401:
                            #expect(screen.element("home.signInAgain") != nil, "Home × 401 missing Sign In Again recovery")
                        case .lanHealthy, .mutatedPayload:
                            #expect(screen.element("collection.resume") != nil || screen.element("home.discover") != nil,
                                    "Home × \(mode.rawValue) failed to render content")
                        default:
                            break
                        }
                    }
                }
            }
        }

        /// Compact phone geometry across key screens under healthy, mutated, and error modes.
        @Test func phoneGeometrySettlesAcrossHealthyMutatedAndOffline() async throws {
            let kinds: [ScreenKind] = [.home, .library, .itemDetail, .search, .settings]
            let modes: [FaultMode] = [.lanHealthy, .mutatedPayload, .offline, .unauthorized401]
            for kind in kinds {
                for mode in modes {
                    let (screen, deviceId) = try await mount(kind, mode: mode, size: Screen.phone)
                    defer {
                        if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
                    }
                    try await screen.settle(quiet: .milliseconds(80), timeout: .seconds(3))
                    let visibleTexts = screen.elements.map(\.text).filter { !$0.isEmpty }
                    #expect(!visibleTexts.isEmpty, "Phone \(kind.rawValue) × \(mode.rawValue) rendered blank")
                }
            }
        }

        /// Away-from-home LAN failover recovers cleanly on Home without an error screen.
        @Test func lanDeadRemoteAliveRecoversOnHomeWithoutError() async throws {
            let (screen, deviceId) = try await mount(.home, mode: .lanDeadRemoteAlive)
            defer {
                if !deviceId.isEmpty { MockJellyfinProtocol.faultsByDeviceId.withLock { $0[deviceId] = nil } }
            }
            try await screen.waitUntil("Home switches to remote") {
                screen.app.session?.server.url == MockJellyfinProtocol.remoteBaseURL
            }
            try await screen.wait(for: "collection.resume")
            #expect(screen.text("Can’t Reach Your Server") == nil)
        }
    }
}
#endif
