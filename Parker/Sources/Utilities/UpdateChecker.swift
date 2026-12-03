import Cocoa
import ThinkingOrbsKit
import SwiftUI

/// Self-update from GitHub Releases (no third-party dependency).
///
/// Release convention (produced by .github/workflows/release.yml):
///   tag "v1.2" or "1.2", with an asset named "Parker.zip" that contains Parker.app.
/// The repository is read from the Info.plist key `PKUpdateRepository` ("owner/repo").
/// It must be public: colleagues have no GitHub token.
final class UpdateChecker {
    static let shared = UpdateChecker()

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: URL
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private let lastCheckKey = "updateLastCheck"
    private let skippedVersionKey = "updateSkippedVersion"
    private var isChecking = false
    private var progressWindow: NSPanel?

    var repository: String? {
        guard let repo = Bundle.main.object(forInfoDictionaryKey: "PKUpdateRepository") as? String,
              repo.contains("/"), !repo.contains("REMPLACER") else { return nil }
        return repo
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Public

    /// Silent check at launch, at most once every 6 hours.
    func checkInBackgroundIfNeeded() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard Date().timeIntervalSince1970 - last > 6 * 3600 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.check(userInitiated: false)
        }
    }

    /// Menu "Rechercher des mises à jour…"
    func checkNow() {
        check(userInitiated: true)
    }

    // MARK: - Check

    private func check(userInitiated: Bool) {
        guard !isChecking else { return }
        guard let repo = repository,
              let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            if userInitiated {
                alert(title: "Mises à jour non configurées",
                      text: "Le dépôt GitHub n'est pas renseigné dans cette version de l'app.")
            }
            return
        }

        isChecking = true
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Parker/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isChecking = false
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)

                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard error == nil, status == 200, let data = data,
                      let release = try? JSONDecoder().decode(Release.self, from: data),
                      !release.draft, !release.prerelease else {
                    if userInitiated {
                        let detail = status == 404
                            ? "Aucune version publiée pour l'instant."
                            : "Impossible de joindre GitHub. Vérifie ta connexion et réessaie."
                        self.alert(title: "Vérification impossible", text: detail)
                    }
                    return
                }

                let latest = Self.normalize(release.tag_name)
                guard Self.compare(latest, Self.normalize(self.currentVersion)) == .orderedDescending else {
                    if userInitiated {
                        self.alert(title: "Parker est à jour",
                                   text: "Tu as la dernière version (\(self.currentVersion)).")
                    }
                    return
                }

                if !userInitiated, UserDefaults.standard.string(forKey: self.skippedVersionKey) == latest {
                    return
                }
                self.offer(release, version: latest)
            }
        }.resume()
    }

    /// The "new features" part of the release text, as plain lines ("• …"): stops at the download
    /// section and removes Markdown marks (titles, bold, code, [text](link)).
    static func featureNotes(from body: String) -> String {
        var lines: [String] = []
        for raw in body.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            let plain = line.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces).lowercased()
            if plain.hasPrefix("télécharger") || plain.hasPrefix("premier lancement") { break }
            if plain.hasPrefix("nouveautés") { continue }
            line = line.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            for mark in ["**", "__", "`"] { line = line.replacingOccurrences(of: mark, with: "") }
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = "• " + line.dropFirst(2) }
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private func offer(_ release: Release, version: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Parker \(version) est disponible"
        var notes = Self.featureNotes(from: release.body ?? "")
        if notes.count > 900 { notes = String(notes.prefix(900)) + "…" }
        alert.informativeText = "Tu as la version \(currentVersion)." + (notes.isEmpty ? "" : "\n\nNouveautés :\n" + notes)
        alert.addButton(withTitle: "Installer et relancer")
        alert.addButton(withTitle: "Plus tard")
        alert.addButton(withTitle: "Ignorer cette version")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // The release also carries the Windows build: take the Mac archive explicitly
            let names = release.assets.map { $0.name.lowercased() }
            let preferred = ["parker-mac.zip", "parker.zip"].first(where: { names.contains($0) })
            let fallback = release.assets.first(where: {
                let n = $0.name.lowercased()
                return n.hasSuffix(".zip") && !n.contains("windows")
            })
            guard let asset = release.assets.first(where: { $0.name.lowercased() == preferred }) ?? fallback else {
                NSWorkspace.shared.open(release.html_url)
                return
            }
            // Only archives signed with Parker's key are installed (see UpdateSignature)
            guard let signature = release.assets.first(where: { $0.name.lowercased() == asset.name.lowercased() + ".sig" }),
                  Self.isOfficialDownload(asset.browser_download_url),
                  Self.isOfficialDownload(signature.browser_download_url) else {
                self.alert(title: "Mise à jour non vérifiable",
                      text: "Cette version n'est pas signée par Parker : elle n'est pas installée automatiquement. Télécharge-la à la main depuis la page GitHub si tu lui fais confiance.")
                NSWorkspace.shared.open(release.html_url)
                return
            }
            install(from: asset.browser_download_url, signature: signature.browser_download_url)
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(version, forKey: skippedVersionKey)
        default:
            break
        }
    }

    // MARK: - Install

    /// Downloads only from this repository's releases, over HTTPS.
    static func isOfficialDownload(_ url: URL) -> Bool {
        guard url.scheme == "https", url.host?.lowercased() == "github.com",
              let repo = shared.repository else { return false }
        return url.path.hasPrefix("/\(repo)/releases/download/")
    }

    private func install(from url: URL, signature signatureURL: URL) {
        showProgress()
        URLSession.shared.dataTask(with: signatureURL) { [weak self] sigData, sigResponse, sigError in
            guard let self = self else { return }
            let sigStatus = (sigResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard sigError == nil, sigStatus == 200, let sigData, sigData.count < 1024 else {
                DispatchQueue.main.async { self.fail("Impossible de récupérer la signature de la mise à jour.") }
                return
            }
            self.download(url, signature: sigData)
        }.resume()
    }

    private func download(_ url: URL, signature: Data) {
        URLSession.shared.downloadTask(with: url) { [weak self] tempURL, response, error in
            guard let self = self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, status == 200, let tempURL = tempURL else {
                DispatchQueue.main.async { self.fail("Le téléchargement a échoué.") }
                return
            }
            do {
                let fm = FileManager.default
                let work = fm.temporaryDirectory.appendingPathComponent("ParkerUpdate-\(UUID().uuidString)")
                try fm.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent("Parker.zip")
                try fm.moveItem(at: tempURL, to: zip)
                guard UpdateSignature.isValid(file: zip, signature: signature) else {
                    try? fm.removeItem(at: work)
                    DispatchQueue.main.async {
                        self.fail("La signature de la mise à jour est invalide : elle n'a pas été installée. Préviens Sholy si ça se reproduit.")
                    }
                    return
                }

                guard Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]) == 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                guard let newApp = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                        .first(where: { $0.pathExtension == "app" }) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                // The app inside must also be intact (code signature not broken)
                guard Self.run("/usr/bin/codesign", ["--verify", "--strict", newApp.path]) == 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                DispatchQueue.main.async { self.replaceAndRelaunch(with: newApp) }
            } catch {
                DispatchQueue.main.async { self.fail("L'archive téléchargée est invalide.") }
            }
        }.resume()
    }

    private func replaceAndRelaunch(with newApp: URL) {
        let current = Bundle.main.bundleURL
        // Running from a build folder: install into /Applications instead of overwriting it
        let target = current.path.hasPrefix("/Applications/")
            ? current
            : URL(fileURLWithPath: "/Applications/Parker.app")

        let parent = target.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            fail("Pas le droit d'écrire dans \(parent). Installe la mise à jour à la main depuis GitHub.")
            return
        }

        // Swap the bundle once this process has exited, then relaunch.
        // Paths are passed as arguments ($1 $2 $3), never pasted into the script text
        let script = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        /bin/rm -rf "$3.old"
        if [ -d "$3" ]; then /bin/mv "$3" "$3.old"; fi
        if /usr/bin/ditto "$2" "$3"; then
          /bin/rm -rf "$3.old"
        else
          /bin/mv "$3.old" "$3"
        fi
        case "$2" in */ParkerUpdate-*/*.app) /bin/rm -rf "$(/usr/bin/dirname "$2")" ;; esac
        /usr/bin/xattr -dr com.apple.quarantine "$3" 2>/dev/null
        /usr/bin/open "$3"
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = ["-c", script, "parker-update",
                          String(ProcessInfo.processInfo.processIdentifier), newApp.path, target.path]
        do {
            try task.run()
        } catch {
            fail("Impossible de lancer l'installation.")
            return
        }
        NSApp.terminate(nil)
    }

    // MARK: - UI helpers

    private func showProgress() {
        let hosting = NSHostingView(rootView: UpdateProgressView())
        let size = hosting.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Mise à jour"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(srgbRed: 17 / 255, green: 24 / 255, blue: 39 / 255, alpha: 1)
        panel.level = .floating
        panel.contentView = hosting
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        progressWindow = panel
    }

    private func fail(_ text: String) {
        progressWindow?.orderOut(nil)
        progressWindow = nil
        alert(title: "Mise à jour impossible", text: text)
    }

    private func alert(title: String, text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Versions

    static func normalize(_ version: String) -> String {
        var v = version.trimmingCharacters(in: .whitespaces)
        if v.lowercased().hasPrefix("v") { v.removeFirst() }
        return v
    }

    /// Numeric comparison: "1.10" > "1.9", "1.2" == "1.2.0"
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let pa = a.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }
}

/// Download in progress: thinking orb + label (the download and unzip take a few seconds).
private struct UpdateProgressView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ActivityPill(text: "Téléchargement de la nouvelle version…", state: .connecting)
            Text("Parker redémarrera tout seul une fois la mise à jour installée.")
                .font(.system(size: 11))
                .foregroundColor(SettingsColor.muted)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 22)
        .padding(.top, 30)
        .padding(.bottom, 20)
    }
}
