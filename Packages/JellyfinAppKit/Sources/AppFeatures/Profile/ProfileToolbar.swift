import JellyfinAPI
import AppCore
import Instrumentation
import DesignSystem
import SwiftUI

/// The sleep timer's choices, for a dialog (TV, iPhone, iPad) or a menu (Mac).
struct SleepTimerOptions: View {
    let timer: SleepTimer

    var body: some View {
        ForEach(SleepTimer.presets, id: \.self) { minutes in
            Button(SleepTimer.title(minutes)) { timer.set(.minutes(minutes)) }
        }
        Button("End of Current Episode") { timer.set(.endOfItem) }
        if timer.isActive {
            Button("Turn Off", role: .destructive) { timer.reset() }
        }
    }
}

#if os(macOS)
/// The Mac's profile corner: the window toolbar's trailing end (each page
/// brings its own toolbar, so the stack gives every page this one).
struct ProfileToolbar: ToolbarContent {
    let app: AppModel

    var body: some ToolbarContent {
        ToolbarSpacer(.flexible)                            // to the trailing end (items follow the page's leading edge)
        if app.accounts.accounts.count > 1 {
            ToolbarItem(placement: .automatic) {
                Button("Switch User", systemImage: "person.2") { app.switchToNextAccount() }
            }
        }
        ToolbarItem(placement: .automatic) {
            Button { app.pendingRoute = .profile } label: {
                UserAvatar(size: 26).environment(app)
            }
            .help(app.session?.account.userName ?? "Profile")
            .accessibilityIdentifier("profile.avatar")
        }
    }
}

extension View {
    func profileToolbar(_ app: AppModel) -> some View { toolbar { ProfileToolbar(app: app) } }
}

#elseif os(iOS)
/// The iPhone's and iPad's profile corner: the trailing end of every page's
/// navigation bar — the TV button and the avatar's menu (Profile, and
/// Downloads and Settings, which have no tab here). The sleep timer is in
/// the player.
struct ProfileToolbar: ToolbarContent {
    let app: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { CastButton() }
        // An iPhone has you as a tab instead.
        if Layout.device != .phone {
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                ProfileMenuItems(app: app)
            } label: {
                UserAvatar(size: 32).environment(app)
                    .accessibilityLabel(app.session?.account.userName ?? "Profile")
            }
            .accessibilityIdentifier("profile.avatar")
        }
        .sharedBackgroundVisibility(.hidden)                   // the picture is the button
        }
    }
}

extension View {
    func profileToolbar(_ app: AppModel) -> some View { toolbar { ProfileToolbar(app: app) } }
}
/// The avatar's menu: your page, and the places with no tab here.
struct ProfileMenuItems: View {
    let app: AppModel

    var body: some View {
        Button("Profile", systemImage: "person.crop.circle") { app.pendingRoute = .profile }
            .accessibilityIdentifier("menu.profile")
        if app.downloads != nil {
            Button("Downloads", systemImage: "arrow.down.circle") { app.pendingRoute = .downloads }
                .accessibilityIdentifier("menu.downloads")
        }
        Button("Settings", systemImage: "gearshape") { app.pendingRoute = .settings("root") }
            .accessibilityIdentifier("menu.settings")
        if app.accounts.accounts.count > 1 {
            Divider()
            Button("Switch User", systemImage: "person.2") { app.switchToNextAccount() }
        }
    }
}

/// You at the top of the sidebar (an iPad, an unfolded phone), as on the
/// TV: your picture and name, opening the avatar's menu.
struct SidebarProfileHeader: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content.tabViewSidebarHeader {
            Menu {
                ProfileMenuItems(app: app)
            } label: {
                HStack(spacing: Space.m) {
                    UserAvatar(size: 36).environment(app)
                    Text(app.session?.account.userName ?? "Profile").font(.lineTitle).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.vertical, Space.s)
            .accessibilityIdentifier("sidebar.profile")
        }
    }
}
/// An iPhone's tab with your picture: you, Downloads, Settings, and the
/// libraries that have no tab — a list, as Settings is.
struct YouPage: View {
    let libraries: [BaseItem]
    @Environment(AppModel.self) private var app
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    /// A line of the page: where it goes.
    private struct Place: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let action: () -> Void
    }

    var body: some View {
        var places: [Place] = []
        if app.downloads != nil { places.append(Place(id: "downloads", title: "Downloads", symbol: "arrow.down.circle") { navigate(.downloads) }) }
        places.append(Place(id: "settings", title: "Settings", symbol: "gearshape") { navigate(.settings("root")) })
        if app.accounts.accounts.count > 1 {
            places.append(Place(id: "switch", title: "Switch User", symbol: "person.2") { app.switchToNextAccount() })
        }
        return Page(nil) {
            Button { navigate(.profile) } label: {
                HStack(spacing: Space.l) {
                    UserAvatar(size: 64).environment(app)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(app.session?.account.userName ?? "You").font(.pageTitleSmall).foregroundStyle(theme.primaryText)
                        Text("Your profile").font(.lineSubtitle).foregroundStyle(theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.symbolSmall.weight(.semibold)).foregroundStyle(theme.secondaryText.opacity(Dim.secondary))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("you.profile")
            LineList(places) { place in
                Line(place.title, leading: .symbol(place.symbol)) { place.action() }
                    .accessibilityIdentifier("you.\(place.id)")
            }
            if !libraries.isEmpty {
                PageSection("Libraries") {
                    LineList(libraries) { library in
                        Line(library.name ?? "Library", leading: .symbol(LibraryIcon.symbol(for: library))) { navigate(.library(library)) }
                    }
                }
            }
        }
    }
}

#else
extension View {
    func profileToolbar(_ app: AppModel) -> some View { self }   // the TV pins it on each tab's page
}
#endif
