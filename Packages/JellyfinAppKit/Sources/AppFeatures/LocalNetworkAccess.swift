import Foundation
import JellyfinAPI
import Network
import Synchronization
#if !os(tvOS)
import dnssd
#endif

/// macOS and iOS ask before an app reaches your home network — but only
/// when it goes looking. A server address alone didn't bring the question
/// up on the Mac (the request just failed as "offline"), so the app looks
/// for a moment at launch, which does.
enum LocalNetworkAccess {
    enum Permission: Sendable, Equatable {
        case granted
        case denied
        case unknown
    }

    /// A short Bonjour look around: the system's question comes up, once.
    @MainActor static func ask() {
        let browser = NWBrowser(for: .bonjour(type: "_bumper._tcp", domain: nil), using: .tcp)
        browser.start(queue: .main)
        Task { try? await Task.sleep(for: .seconds(3)); browser.cancel() }
    }

    /// Probes whether the OS is actively denying Local Network permission
    /// (`kDNSServiceErr_PolicyDenied`), distinguishing "permission is off"
    /// from simply being away from your home Wi-Fi.
    static func checkPermission() async -> Permission {
        #if os(tvOS)
        return .granted
        #else
        return await withCheckedContinuation { continuation in
            let settled = Mutex(false)
            let browser = NWBrowser(for: .bonjour(type: "_bumper._tcp", domain: nil), using: .tcp)

            @Sendable func finish(_ result: Permission) {
                let shouldResume = settled.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                guard shouldResume else { return }
                browser.cancel()
                continuation.resume(returning: result)
            }

            browser.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.granted)
                case .waiting(let error), .failed(let error):
                    if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        finish(.denied)
                    } else if case .posix(let code) = error, code == .EPERM {
                        finish(.denied)
                    }
                default:
                    break
                }
            }

            let queue = DispatchQueue(label: "com.kristianfreeman.bumper.localnetwork-check")
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.2) {
                finish(.unknown)
            }
        }
        #endif
    }

    /// A server on this network (a .local name, a bare host name, a private
    /// address): the kind Local Network access is for (excluding loopback).
    static func isLocal(_ url: URL) -> Bool { url.isOnLocalNetwork && !url.isLoopback }

    /// Settings → Privacy & Security → Local Network (the Mac); this app's
    /// own page in Settings (iPhone, iPad).
    static var settingsURL: URL? {
        #if os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
        #elseif os(iOS)
        URL(string: "app-settings:")
        #else
        nil
        #endif
    }
}
