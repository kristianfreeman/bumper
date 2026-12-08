import AppCore
import Foundation
import Instrumentation
import JellyfinAPI
import PlaybackCore

enum SubtitleSearchState: Equatable {
    case idle, searching
    case results([FoundSubtitle])
    /// The server is downloading the pick and adding it to the item.
    case adding(String)
    case failed(String)
}

/// "Find Subtitles": the person's own Jellyfin server searches its subtitle
/// providers (the OpenSubtitles plugin, on the server owner's account — no
/// shared quota), Jev judges which fits this file best, and the server
/// downloads the pick beside the video, so every app sees it from then on.
extension PlayerController {
    func findSubtitles() async {
        guard let plan, let client = app.session?.client else { return }
        subtitleSearch = .searching
        let language = Self.preferredLanguage()
        let candidates: [RemoteSubtitle]
        do {
            candidates = try await client.remoteSubtitles(itemId: plan.item.id, language: language)
        } catch JellyfinError.forbidden {
            subtitleSearch = .failed("Your Jellyfin account isn't allowed to manage subtitles. The server's admin can turn that on in Users.")
            return
        } catch {
            subtitleSearch = .failed("Your server couldn't search for subtitles. Is a subtitle plugin (like OpenSubtitles) installed?")
            return
        }
        guard !candidates.isEmpty else {
            subtitleSearch = .failed("Your server found no \(Self.languageName(language)) subtitles. If it has no subtitle plugin yet, add OpenSubtitles in Jellyfin's dashboard.")
            return
        }
        let (ranked, judgedBy) = await app.subtitleRanker.rank(candidates, for: Self.file(for: plan))
        TraceFile.write("subtitles", "\(candidates.count) found, judged on \(judgedBy); best \(ranked.first?.confidenceText ?? "-")")
        subtitleSearch = .results(Array(ranked.prefix(12)))
    }

    /// Has the server download the pick, waits for it to join the item, and
    /// turns it on. The panel stays open on "Adding…" until then, so a
    /// failure is seen; true once it's playing. The server re-reads the file
    /// after saving it, which on a NAS takes a while: up to `wait`.
    @discardableResult
    func use(_ found: FoundSubtitle, wait: Duration = .seconds(30)) async -> Bool {
        guard let plan, let client = app.session?.client else { return false }
        let before = Set(plan.mediaSource.subtitleStreams.map(\.index))
        subtitleSearch = .adding(found.name)
        TraceFile.write("subtitles", "adding \(found.id) (\(found.confidenceText)); \(before.count) streams before")
        // Jellyfin answers the download 204 even when it failed; why goes in
        // its activity log (admins can read it). What's there before ours:
        let seen: Int64?
        do { seen = try await client.recentActivity(limit: 1).first?.id ?? 0 } catch { seen = nil }
        let started = ContinuousClock.now
        do {
            try await client.downloadRemoteSubtitle(itemId: plan.item.id, subtitleId: found.id)
        } catch {
            TraceFile.write("subtitles", "server couldn't download \(found.id): \(Self.describe(error))")
            subtitleSearch = .failed(Self.downloadFailure(error))
            return false
        }
        TraceFile.write("subtitles", "server answered in \(Self.ms(ContinuousClock.now - started)) ms; waiting for the stream\(seen == nil ? " (can't read its activity log)" : "")")
        // The server saves it and adds it to the item: wait for the new stream.
        while ContinuousClock.now - started < wait {
            if let seen, let failure = (try? await client.recentActivity())?.first(where: {
                $0.id > seen && $0.type == "SubtitleDownloadFailure" && $0.isAbout(item: plan.item.id)
            }) {
                TraceFile.write("subtitles", "server says: \(failure.name): \(failure.overview ?? "no reason given")")
                subtitleSearch = .failed(Self.providerFailure(failure.overview))
                return false
            }
            if let item = try? await client.item(id: plan.item.id),
               let source = item.mediaSources?.first(where: { $0.id == plan.mediaSource.id }) ?? item.mediaSources?.first,
               let added = source.subtitleStreams.first(where: { !before.contains($0.index) }) {
                self.plan?.mediaSource.mediaStreams = source.mediaStreams
                await selectSubtitle(added.index)
                foundSubtitle = found
                if case .adding = subtitleSearch { subtitleSearch = .idle }
                TraceFile.write("subtitles", "using \(found.id) as stream \(added.index) (\(added.codec ?? "?"), external \(added.isExternal == true)) after \(Self.ms(ContinuousClock.now - started)) ms; now: \(subtitleStatus)")
                return true
            }
            try? await Task.sleep(for: .seconds(1))
        }
        TraceFile.write("subtitles", "\(found.id) no new stream on the item, and no failure in the activity log, after \(Int(wait.seconds)) s")
        subtitleSearch = .failed(seen == nil
            ? "Your server didn't add it. Jellyfin doesn't say why to this account: its admin can see the reason in the dashboard's Activity."
            : "Your server is still adding it. It can take a minute on a slow drive: open Subtitles again shortly.")
        return false
    }

    nonisolated static func downloadFailure(_ error: Error) -> String {
        switch error as? JellyfinError {
        case .forbidden?: "Your Jellyfin account isn't allowed to add subtitles. The server's admin can turn that on in Users."
        case .server(let status, let message)?:
            "Your server couldn't save that one (\(status)\(message.map { ": \($0)" } ?? "")). It may not be able to write beside the video: in Jellyfin's dashboard, let it save subtitles in its metadata folder instead."
        default: "Your server couldn't download that one. Try another."
        }
    }

    /// What the server's activity log said, for the person: the provider's
    /// own words, with what usually fixes it.
    nonisolated static func providerFailure(_ reason: String?) -> String {
        let said = reason.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let lower = said?.lowercased() ?? ""
        let hint: String
        if lower.contains("quota") || lower.contains("limit") || lower.contains("406") || lower.contains("429") {
            hint = "OpenSubtitles' daily download limit is used up. It resets within a day, or a VIP account raises it."
        } else if lower.contains("401") || lower.contains("403") || lower.contains("login") || lower.contains("unauthor") || lower.contains("credential") {
            hint = "The server's OpenSubtitles plugin couldn't sign in: check its username and password in Jellyfin's dashboard (Plugins)."
        } else if lower.contains("access") || lower.contains("denied") || lower.contains("read-only") || lower.contains("permission") {
            hint = "Your server couldn't write the file beside the video. In the library's settings, turn off saving subtitles with media."
        } else {
            hint = "Try another, or check the subtitle plugin in Jellyfin's dashboard."
        }
        return said.map { "Your server couldn't get it: \u{201C}\($0)\u{201D} \(hint)" } ?? "Your server couldn't get it. \(hint)"
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch error as? JellyfinError {
        case .server(let status, let message)?: "HTTP \(status)\(message.map { " \($0.prefix(200))" } ?? "")"
        case let e?: "\(e)"
        case nil: error.localizedDescription
        }
    }

    nonisolated static func ms(_ d: Duration) -> Int { Int(d.seconds * 1000) }

    /// What we know about the file, for judging the fit.
    nonisolated static func file(for plan: PlaybackPlan) -> SubtitleFile {
        let item = plan.item
        let source = plan.mediaSource
        let video = (source.mediaStreams ?? []).first { $0.type == .video }
        return SubtitleFile(
            title: item.seriesName ?? item.name ?? "",
            year: item.productionYear,
            season: item.kind == .episode ? item.parentIndexNumber : nil,
            episode: item.kind == .episode ? item.indexNumber : nil,
            fileName: source.path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? source.name,
            fps: video?.realFrameRate ?? video?.averageFrameRate,
            durationSeconds: item.runTimeTicks.map { Double($0) / Double(BaseItem.ticksPerSecond) })
    }

    /// ISO 639-2 ("eng"), from the device's preferred language.
    nonisolated static func preferredLanguage() -> String {
        let code = Locale.preferredLanguages.first.flatMap { Locale.Language(identifier: $0).languageCode } ?? Locale.LanguageCode("en")
        return code.identifier(.alpha3) ?? "eng"
    }

    nonisolated static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? "matching"
    }
}
