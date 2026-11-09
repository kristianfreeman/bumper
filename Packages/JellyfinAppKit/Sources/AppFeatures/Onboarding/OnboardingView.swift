import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

/// Server → who's watching → signed in. Servers on the network are found on
/// their own, so most people never type an address; Quick Connect and
/// password-less profiles mean most never type a password with the remote.
struct OnboardingView: View {
    @Environment(\.theme) private var theme
    @State private var server: ServerRecord?

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundGradient.ignoresSafeArea()
                if let server {
                    SignInView(server: server) { self.server = nil }
                        .transition(.opacity)
                } else {
                    ServerConnectView { self.server = $0 }
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: server)
            .hidesNavigationBar()
        }
    }
}

/// "TV", "Mac", "iPad", "iPhone": what this device is called in the copy.
private var thisDevice: String {
    switch Layout.device { case .tv: "TV"; case .mac: "Mac"; case .pad: "iPad"; case .phone: "iPhone" }
}

/// The page's words: a small eyebrow, a headline, a line of lede — the
/// same voice as Home and the collection pages.
private struct OnboardingHeader: View {
    var eyebrow: String? = nil
    let title: String
    let lede: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let eyebrow { Eyebrow(eyebrow) }
            PageHeader(title, lede: lede)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ServerConnectView: View {
    let onConnected: (ServerRecord) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var discovered: [DiscoveredServer] = []
    @State private var searched = false
    @State private var address = ""
    @State private var typing = false
    @State private var error: String?
    @State private var connecting: String?

    /// Found on the network and not already listed as used before.
    private var fresh: [DiscoveredServer] {
        discovered.filter { d in !app.accounts.servers.contains { $0.url.absoluteString == d.address || $0.id == d.id } }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.xl) {
                OnboardingHeader(
                    title: "Welcome to \(Brand.displayName)",
                    lede: "\(Brand.displayName) plays straight from your Jellyfin server. It's usually right here on your network — pick it below."
                )
                VStack(alignment: .leading, spacing: Space.s) {
                    if !app.accounts.servers.isEmpty {
                        GroupLabel("Used before")
                        ForEach(app.accounts.servers) { s in
                            ServerRow(s.name, detail: s.url.absoluteString, symbol: "clock.arrow.circlepath") { onConnected(s) }
                                .accessibilityIdentifier("onboarding.server.\(s.id)")
                        }
                    }
                    GroupLabel("On your network")
                        .accessibilityIdentifier("onboarding.network")
                    ForEach(fresh) { d in
                        ServerRow(d.name, detail: d.address, symbol: "server.rack", busy: connecting == d.address) { connect(d.address) }
                            .accessibilityIdentifier("onboarding.server.\(d.id)")
                    }
                    if fresh.isEmpty {
                        HStack(spacing: Space.s) {
                            if !searched || discovered.isEmpty { ProgressView() }
                            Text(searched ? "Still looking. If it's on another network, type its address." : "Looking…")
                                .font(.detailText).foregroundStyle(theme.secondaryText)
                        }
                        .frame(minHeight: Size.thumb)
                    }
                }
                .tvFocusSection()
                HStack(spacing: Space.s) {
                    Pill("Type an Address", systemImage: "keyboard", size: .small, alwaysShowsTitle: true) { typing = true }
                        .accessibilityIdentifier("onboarding.address")
                    if connecting != nil && fresh.allSatisfy({ $0.address != connecting }) { ProgressView() }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.detailText).foregroundStyle(theme.warning)
                        .frame(maxWidth: Size.form, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Layout.horizontalMargin)
        .padding(.top, Space.xxxl)
        .alert("Server address", isPresented: $typing) {
            TextField("192.168.1.10:8096", text: $address)
                .textContentType(.URL)
                .onSubmit { connect(address); typing = false }
            Button("Connect") { connect(address) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The address you'd open in a browser to reach Jellyfin.")
        }
        .task {
            // Tests: `-onboardServer <url>` picks that server straight away.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-onboardServer"), i + 1 < args.count { connect(args[i + 1]) }
            while !Task.isCancelled {
                // On iPhone/iPad the broadcast needs Apple's multicast
                // entitlement (requested); until then the address is typed.
                let found = await ServerDiscovery.discover()
                if !found.isEmpty { discovered = found }
                searched = true
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func connect(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, connecting == nil else { return }
        if !text.contains("://") { text = "http://" + text }
        if URLComponents(string: text)?.port == nil, !text.hasPrefix("https"), text.filter({ $0 == ":" }).count == 1 { text += ":8096" }
        guard let url = URL(string: text) else { error = JellyfinError.invalidURL.localizedDescription; return }
        connecting = raw
        error = nil
        Task {
            defer { connecting = nil }
            do {
                let info = try await app.accounts.anonymousClient(for: url).publicSystemInfo()
                guard info.isSupported else { throw JellyfinError.unsupportedServer(version: info.version ?? "?") }
                let record = ServerRecord(id: info.id ?? url.absoluteString, name: info.serverName ?? url.host() ?? "Jellyfin", url: url, version: info.version)
                app.accounts.upsert(server: record)
                onConnected(record)
            } catch {
                self.error = "Couldn't reach \(url.host() ?? text). \(error.localizedDescription)"
            }
        }
    }
}

struct SignInView: View {
    let server: ServerRecord
    let onBack: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var users: [UserDto] = []
    @State private var loadedUsers = false
    @State private var quickConnectCode: String?
    @State private var username = ""
    @State private var password = ""
    @State private var askingPassword = false
    @State private var error: String?
    @State private var busy: String?

    var body: some View {
        // Side by side on the TV, Mac and iPad; stacked on a phone. (The
        // card used to squeeze the left column and its buttons.)
        ScrollView {
        SideBySide {
            VStack(alignment: .leading, spacing: Space.xl) {
                OnboardingHeader(
                    eyebrow: server.name,
                    title: "Who's watching?",
                    lede: users.isEmpty && loadedUsers
                        ? "Sign in with your Jellyfin name and password\(quickConnectCode == nil ? "" : ", or approve this \(thisDevice) from another device")."
                        : "Pick your profile\(quickConnectCode == nil ? "" : ", or approve this \(thisDevice) from another device"). \(Brand.displayName) remembers you after this."
                )
                if !users.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: Layout.cardSpacing) {
                            ForEach(users) { user in
                                ProfileTile(user.name ?? "", caption: user.hasPassword == false ? " " : "Password", busy: busy == user.name) {
                                    UserPicture(user: user, server: server, size: $0)
                                } action: { pick(user) }
                                .accessibilityIdentifier("onboarding.user.\(user.name ?? user.id)")
                            }
                        }
                        .padding(.vertical, Space.l)
                        .padding(.horizontal, Space.s)
                    }
                    .tvScrollClipDisabled()
                    .tvFocusSection()
                }
                HStack(spacing: Space.s) {
                    Pill(users.isEmpty ? "Sign In" : "Someone Else", systemImage: "person.badge.key", size: .small,
                         prominent: users.isEmpty && loadedUsers, alwaysShowsTitle: true) {
                        username = ""
                        askingPassword = true
                    }
                    .accessibilityIdentifier("onboarding.signIn")
                    Pill("Other Server", systemImage: "arrow.left", size: .small, alwaysShowsTitle: true, action: onBack)
                        .accessibilityIdentifier("onboarding.back")
                }
                .fixedSize()                  // never squeezed narrower than their labels (a click on the text missed)
                .tvFocusSection()
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.detailText).foregroundStyle(theme.warning)
                }
                Spacer(minLength: 0)
            }
            .frame(minWidth: Size.sideColumn, alignment: .leading)
            if let code = quickConnectCode {
                CodeCard("Quick Connect", symbol: "iphone.radiowaves.left.and.right", code: code,
                         message: "In \(Brand.displayName) on another device (Settings → Approve a Device), or in Jellyfin under your profile → Quick Connect, enter this code. This \(thisDevice) signs in on its own.",
                         identifier: "quickconnect.code")
                    .padding(.top, Space.xl)
            }
        }
        .padding(.horizontal, Layout.horizontalMargin)
        .padding(.top, Space.xxxl)
        }
        .alert(username.isEmpty ? "Sign in to \(server.name)" : "Password for \(username)", isPresented: $askingPassword) {
            if users.first(where: { $0.name == username }) == nil {
                TextField("Name", text: $username).textContentType(.username)
            }
            SecureField("Password", text: $password).textContentType(.password)
                .onSubmit { signIn(); askingPassword = false }
            Button("Sign In") { signIn() }
            Button("Cancel", role: .cancel) { password = "" }
        }
        .task { await loadUsers() }
        .task { await runQuickConnect() }
    }

    private func pick(_ user: UserDto) {
        username = user.name ?? ""
        password = ""
        if user.hasPassword == false { signIn() } else { askingPassword = true }
    }

    private func loadUsers() async {
        users = (try? await app.accounts.client(for: server).publicUsers()) ?? []
        loadedUsers = true
    }

    /// Initiates Quick Connect and polls until approved on another device.
    private func runQuickConnect() async {
        let client = app.accounts.client(for: server)
        let state: QuickConnectState
        do {
            guard try await client.quickConnectEnabled() else { TraceFile.write("onboarding", "Quick Connect is off on \(server.name)"); return }
            state = try await client.quickConnectInitiate()
        } catch {
            TraceFile.write("onboarding", "Quick Connect didn't start: \(error)")
            return
        }
        quickConnectCode = state.code
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            guard let s = try? await client.quickConnectState(secret: state.secret) else { continue }
            if s.authenticated {
                if let result = try? await client.authenticate(quickConnectSecret: state.secret) {
                    TraceFile.write("onboarding", "signed in with Quick Connect")
                    app.didSignIn(app.accounts.signIn(server: server, result: result))
                }
                return
            }
        }
    }

    private func signIn() {
        guard !username.isEmpty, busy == nil else { return }
        busy = username
        error = nil
        let name = username, secret = password
        password = ""
        Task {
            defer { busy = nil }
            do {
                let result = try await app.accounts.client(for: server).authenticate(username: name, password: secret)
                TraceFile.write("onboarding", "signed in with a profile")
                app.didSignIn(app.accounts.signIn(server: server, result: result))
            } catch JellyfinError.unauthorized {
                error = "That password didn't work for \(name)."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// A profile's picture, or its initials, at `size`.
private struct UserPicture: View {
    let user: UserDto
    let server: ServerRecord
    let size: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            Monogram(user.name ?? "?", size: size)
            if let tag = user.primaryImageTag {
                let px = Int(size * scale)
                RemoteImage(request: ImageRequest(url: app.accounts.client(for: server).userImageURL(userId: user.id, tag: tag, size: px), maxPixelSize: px))
            }
        }
    }
}
