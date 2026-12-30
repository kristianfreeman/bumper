import AppCore
import DesignSystem
import Instrumentation
import JellyfinAPI
import SwiftUI

/// Server → who's watching → signed in. Servers on the network are found on
/// their own, so most people never type an address; Quick Connect and
/// password-less profiles mean most never type a password with the remote.
struct OnboardingView: View {
    var initialServer: ServerRecord? = nil
    var onCancel: (() -> Void)? = nil
    @Environment(\.theme) private var theme
    @State private var server: ServerRecord?

    init(initialServer: ServerRecord? = nil, onCancel: (() -> Void)? = nil) {
        self.initialServer = initialServer
        self.onCancel = onCancel
        _server = State(initialValue: initialServer)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundGradient.ignoresSafeArea()
                if let server {
                    SignInView(server: server, onBack: { self.server = nil }, onCancel: onCancel)
                        .transition(.opacity)
                } else {
                    ServerConnectView(onCancel: onCancel) { self.server = $0 }
                        .transition(.opacity)
                }
            }
            .animation(Motion.change, value: server)
            .hidesNavigationBar()
            .tvExitCommand(perform: onCancel)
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
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let eyebrow {
                Text(eyebrow.uppercased())
                    .font(.labelText.weight(.bold)).tracking(2)
                    .foregroundStyle(theme.secondaryText)
            }
            Text(title)
                .font(.pageTitle)
                .foregroundStyle(theme.primaryText)
            Text(lede)
                .font(.sectionTitle)
                .foregroundStyle(theme.secondaryText)
                .frame(maxWidth: 820, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A server to pick: one wide row that lifts and turns white when focused,
/// like a pill opened all the way.
private struct ServerRow: View {
    let name: String
    let detail: String
    let symbol: String
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { ServerRowFace(name: name, detail: detail, symbol: symbol, busy: busy) }
            .buttonStyle(PillButtonStyle())
    }
}

private struct ServerRowFace: View {
    let name: String
    let detail: String
    let symbol: String
    let busy: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let iconBox = Layout.pick(tv: 72, mac: 48, pad: 52, phone: 44)
        HStack(spacing: Layout.device == .phone ? Space.m : Space.xl) {
            Image(systemName: symbol)
                .font(.symbol)
                .frame(width: iconBox, height: iconBox)
                .background(focused ? Color.black.opacity(Dim.wash) : theme.primaryText.opacity(Dim.wash), in: .circle)
                .foregroundStyle(focused ? .black : theme.primaryText)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(name).font(.lineTitle)
                Text(detail).font(.detailText).opacity(Dim.secondary).truncationMode(.middle)
            }
            .lineLimit(1)
            Spacer(minLength: Space.m)
            if busy {
                ProgressView()
            } else if Platform.isTV || Platform.isMac {
                Image(systemName: "arrow.right").font(.symbol).opacity(focused ? 1 : 0)
            }
        }
        .foregroundStyle(focused ? .black : theme.primaryText)
        .padding(.horizontal, Layout.device == .phone ? Space.l : Space.xl)
        .padding(.vertical, Layout.device == .phone ? Space.m : Space.l)
        .frame(maxWidth: 820)
        .background(focused ? Color.white : theme.primaryText.opacity(Dim.wash), in: .rect(cornerRadius: Radius.large))
        .scaleEffect(focused ? 1.04 : 1)
        .shadowWhen(focused, color: .black.opacity(Dim.trace), radius: 20, y: 10)
        .animation(Motion.focus, value: focused)
    }
}

struct ServerConnectView: View {
    var onCancel: (() -> Void)? = nil
    let onConnected: (ServerRecord) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    @State private var discovered: [DiscoveredServer] = []
    @State private var searched = false
    @State private var address = ""
    @State private var typing = false
    @State private var error: String?
    @State private var connecting: String?
    @State private var diagStatus: String?
    @State private var sendingDiagnostics = false

    /// Found on the network and not already listed as used before.
    private var fresh: [DiscoveredServer] {
        discovered.filter { d in !app.accounts.servers.contains { $0.url.absoluteString == d.address || $0.id == d.id } }
    }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: Platform.isTV ? Space.xxxl : Space.xl) {
                    OnboardingHeader(
                        title: "Welcome to \(Brand.displayName)",
                        lede: "\(Brand.displayName) plays straight from your Jellyfin server. It's usually right here on your network — pick it below."
                    )
                    VStack(alignment: .leading, spacing: Space.l) {
                        if !app.accounts.servers.isEmpty {
                            SectionLabel("Used before")
                            ForEach(app.accounts.servers) { s in
                                let detail = s.allURLs.count > 1 ? "\(s.url.absoluteString) (+\(s.allURLs.count - 1) saved)" : s.url.absoluteString
                                ServerRow(name: s.name, detail: detail, symbol: "clock.arrow.circlepath", busy: connecting == s.id) { connectSaved(s) }
                                    .accessibilityIdentifier("onboarding.server.\(s.id)")
                            }
                        }
                        SectionLabel("On your network")
                            .accessibilityIdentifier("onboarding.network")
                        ForEach(fresh) { d in
                            ServerRow(name: d.name, detail: d.address, symbol: "server.rack", busy: connecting == d.address) { connect(d.address) }
                                .accessibilityIdentifier("onboarding.server.\(d.id)")
                        }
                        if fresh.isEmpty {
                            HStack(spacing: Space.l) {
                                if !searched || discovered.isEmpty { ProgressView() }
                                Text(searched ? "Still looking. If it's on another network, type its address." : "Looking…")
                                    .font(.detailText).foregroundStyle(theme.secondaryText)
                            }
                            .frame(height: 72)
                        }
                    }
                    .tvFocusSection()
                    HStack(spacing: Space.l) {
                        Pill("Type an Address", systemImage: "keyboard", size: .small, alwaysShowsTitle: true) { typing = true }
                            .accessibilityIdentifier("onboarding.address")
                        if let onCancel {
                            Pill("Cancel", systemImage: "xmark", size: .small, alwaysShowsTitle: true, action: onCancel)
                                .accessibilityIdentifier("onboarding.cancel")
                        }
                        if connecting != nil
                            && fresh.allSatisfy({ $0.address != connecting })
                            && app.accounts.servers.allSatisfy({ $0.id != connecting }) {
                            ProgressView()
                        }
                    }
                    .tvFocusSection()
                    if let error {
                        VStack(alignment: .leading, spacing: Space.m) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.detailText).foregroundStyle(.red)
                                .frame(maxWidth: 820, alignment: .leading)
                            Pill(sendingDiagnostics ? "Sending…" : "Send Diagnostics", systemImage: "ladybug", size: .small, alwaysShowsTitle: true) {
                                sendDiagnostics(error)
                            }
                            .accessibilityIdentifier("onboarding.sendDiagnostics")
                            if let diagStatus {
                                Text(diagStatus).font(.smallText).foregroundStyle(theme.secondaryText)
                            }
                        }
                        .tvFocusSection()
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Layout.horizontalMargin)
            .padding(.top, Platform.isTV ? Space.huge : Space.xxl)
            .padding(.bottom, Space.xxl)
        }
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

    /// Picks the best reachable address among all saved local/remote URLs
    /// for a previously-used server before entering SignInView, so away-from-home
    /// sign-in fails over automatically instead of timing out on a home LAN IP.
    private func connectSaved(_ server: ServerRecord) {
        guard connecting == nil else { return }
        if server.allURLs.count <= 1 {
            onConnected(server)
            return
        }
        connecting = server.id
        error = nil
        diagStatus = nil
        Task {
            defer { connecting = nil }
            let probeSession = app.accounts.makeProbeSession(timeout: 5)
            defer { probeSession.finishTasksAndInvalidate() }
            let info = app.accounts.clientInfo(forUser: nil)
            if let hit = await ServerReachability.pickReachable(for: server, probe: { url in
                let client = JellyfinClient(baseURL: url, clientInfo: info, session: probeSession)
                return try? await client.publicSystemInfo()
            }) {
                var discovered = [hit.url]
                if let localURL = ServerReachability.reportedLocalURL(from: hit.info) { discovered.append(localURL) }
                let resolved = server.merging(addresses: discovered, active: hit.url)
                app.accounts.upsert(server: resolved)
                onConnected(resolved)
            } else {
                self.error = "Couldn't reach \(server.name) at any saved address. Try typing a remote address."
            }
        }
    }

    private func sendDiagnostics(_ message: String) {
        guard !sendingDiagnostics else { return }
        sendingDiagnostics = true
        diagStatus = nil
        Task {
            defer { sendingDiagnostics = false }
            do {
                let code = try await app.sendDiagnostics(playbackError: "Onboarding: \(message)")
                diagStatus = "Sent · Code \(code)"
            } catch {
                diagStatus = error.localizedDescription
            }
        }
    }

    private func connect(_ raw: String) {
        guard connecting == nil, let url = ServerRecord.normalizeAddress(raw) else {
            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { error = JellyfinError.invalidURL.localizedDescription }
            return
        }
        connecting = raw
        error = nil
        diagStatus = nil
        Task {
            defer { connecting = nil }
            do {
                let info = try await app.accounts.anonymousClient(for: url).publicSystemInfo()
                guard info.isSupported else { throw JellyfinError.unsupportedServer(version: info.version ?? "?") }
                let alternate = ServerReachability.reportedLocalURL(from: info).map { [$0] } ?? []
                let record = ServerRecord(id: info.id ?? url.absoluteString, name: info.serverName ?? url.host() ?? "Jellyfin", url: url, version: info.version, alternateURLs: alternate)
                app.accounts.upsert(server: record)
                onConnected(record)
            } catch {
                self.error = "Couldn't reach \(url.host() ?? raw). \(error.localizedDescription)"
            }
        }
    }
}

private struct SectionLabel: View {
    let text: String
    @Environment(\.theme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.lineTitle).foregroundStyle(theme.secondaryText).padding(.top, Space.s)
    }
}

struct SignInView: View {
    let server: ServerRecord
    let onBack: () -> Void
    var onCancel: (() -> Void)? = nil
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
        let layout = Layout.device == .phone ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xxl)) : AnyLayout(HStackLayout(alignment: .top, spacing: Layout.device == .tv ? 90 : 48))
        ScrollView {
        layout {
            VStack(alignment: .leading, spacing: Layout.shelfSpacing + 8) {
                OnboardingHeader(
                    eyebrow: server.name,
                    title: "Who's watching?",
                    lede: users.isEmpty && loadedUsers
                        ? "Sign in with your Jellyfin name and password\(quickConnectCode == nil ? "" : ", or approve this \(thisDevice) from another device")."
                        : "Pick your profile\(quickConnectCode == nil ? "" : ", or approve this \(thisDevice) from another device"). \(Brand.displayName) remembers you after this."
                )
                if !users.isEmpty {
                    ScrollingControlRow {
                        ForEach(users) { user in
                            ProfileButton(user: user, server: server, busy: busy == user.name) { pick(user) }
                                .accessibilityIdentifier("onboarding.user.\(user.name ?? user.id)")
                        }
                    }
                }
                HStack(spacing: Space.l) {
                    Pill(users.isEmpty ? "Sign In" : "Someone Else", systemImage: "person.badge.key", size: .small,
                         prominent: users.isEmpty && loadedUsers, alwaysShowsTitle: true) {
                        username = ""
                        askingPassword = true
                    }
                    .accessibilityIdentifier("onboarding.signIn")
                    Pill("Other Server", systemImage: "arrow.left", size: .small, alwaysShowsTitle: true, action: onBack)
                        .accessibilityIdentifier("onboarding.back")
                    if let onCancel {
                        Pill("Cancel", systemImage: "xmark", size: .small, alwaysShowsTitle: true, action: onCancel)
                            .accessibilityIdentifier("onboarding.cancel")
                    }
                }
                .fixedSize()                  // never squeezed narrower than their labels (a click on the text missed)
                .tvFocusSection()
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.detailText).foregroundStyle(.red)
                }
                Spacer(minLength: 0)
            }
            .frame(minWidth: Layout.device == .phone ? nil : 380, alignment: .leading)
            if let code = quickConnectCode {
                QuickConnectCard(code: code)
            }
        }
        .padding(.horizontal, Layout.horizontalMargin)
        .padding(.top, Platform.isTV ? 90 : 48)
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

/// A profile: its picture (or initials) in a circle, the name beneath; the
/// circle lifts and rings white when focused.
private struct ProfileButton: View {
    let user: UserDto
    let server: ServerRecord
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { ProfileFace(user: user, server: server, busy: busy) }
            .buttonStyle(PillButtonStyle())
            .accessibilityLabel(user.name ?? "")
    }
}

private struct ProfileFace: View {
    let user: UserDto
    let server: ServerRecord
    let busy: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme
    @Environment(\.displayScale) private var scale

    private let size: CGFloat = Platform.isTV ? 170 : 110

    var body: some View {
        VStack(spacing: Space.xl) {
            ZStack {
                Monogram(user.name ?? "?", size: size)
                if let tag = user.primaryImageTag {
                    let px = Int(size * scale)
                    RemoteImage(request: ImageRequest(url: app.accounts.client(for: server).userImageURL(userId: user.id, tag: tag, size: px), maxPixelSize: px))
                }
                if busy { Circle().fill(.black.opacity(Dim.tertiary)); ProgressView() }
            }
            .frame(width: size, height: size)
            .clipShape(.circle)
            .overlay { Circle().strokeBorder(theme.colorScheme == .light ? theme.primaryText : .white, lineWidth: focused ? 6 : 0) }
            .scaleEffect(focused ? 1.1 : 1)
            .shadowWhen(focused, color: .black.opacity(Dim.tertiary), radius: 24, y: 12)
            Text(user.name ?? "")
                .font(.lineTitle)
                .foregroundStyle(focused ? theme.primaryText : theme.secondaryText)
                .lineLimit(1)
            Text(user.hasPassword == false ? " " : "Password")
                .font(.fineText).foregroundStyle(theme.secondaryText.opacity(Dim.secondary))
        }
        .frame(width: size + 40)
        .animation(Motion.focus, value: focused)
    }

}

/// The code, big, with where to enter it.
private struct QuickConnectCard: View {
    let code: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Label("Quick Connect", systemImage: "iphone.radiowaves.left.and.right")
                .font(.lineTitle).foregroundStyle(theme.primaryText)
            HStack(spacing: Space.m) {
                ForEach(Array(code.enumerated()), id: \.offset) { _, c in
                    if c == " " { Color.clear.frame(width: 14, height: 1) } else {
                    Text(String(c))
                        .font(.system(size: Platform.isTV ? 64 : 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(theme.primaryText)
                        .frame(width: Platform.isTV ? 64 : 42, height: Platform.isTV ? 92 : 60)
                        .background(theme.primaryText.opacity(Dim.wash), in: .rect(cornerRadius: Radius.medium))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(code)
            .accessibilityIdentifier("quickconnect.code")
            Text("In \(Brand.displayName) on another device (Settings → Approve a Device), or in Jellyfin under your profile → Quick Connect, enter this code. This \(thisDevice) signs in on its own.")
                .font(.detailText).foregroundStyle(theme.secondaryText)
                .frame(maxWidth: 520, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.xxxl)
        .background(theme.surface.opacity(Dim.tertiary), in: .rect(cornerRadius: Radius.large))
        .padding(.top, Space.huge)
    }
}
