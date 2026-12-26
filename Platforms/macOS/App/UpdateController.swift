import Foundation
import AppKit
import UniformTypeIdentifiers
import FocusLockCore
import FocusLockXPC

enum UpdateError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// Manual, offline in-app updater ("Install Update from File…").
///
/// The user downloads a release in a browser and selects the `.zip`, `.dmg`
/// or `.app` here. The controller extracts it to a temporary directory,
/// verifies the code signature, Team ID, embedded system extensions and
/// version with `UpdateVerifier`, and asks the daemon to install the verified
/// bundle. The daemon verifies it again and refuses during a strict session.
/// FOCUS LOCK makes no network request for updates and never downloads
/// anything by itself.
final class UpdateController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working(String)
        case verified(path: String, shortVersion: String?, build: Int?)
        case installed
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var currentVersionText: String

    private var temporaryDirectory: URL?

    init() {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        currentVersionText = "\(short) (build \(build))"
    }

    /// Opens a file chooser for the downloaded update and verifies it.
    func chooseUpdate() {
        let panel = NSOpenPanel()
        panel.title = "Choose a downloaded FOCUS LOCK update"
        panel.message = "Select a FOCUS LOCK.app, a release .zip or a .dmg that you downloaded in your browser. FOCUS LOCK verifies it first; nothing is downloaded."
        panel.prompt = "Verify"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle, .zip, .diskImage]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        prepare(candidate: url)
    }

    func reset() {
        cleanup()
        phase = .idle
    }

    /// Asks the daemon to install the verified bundle.
    func install(using model: AppModel) {
        guard case .verified(let path, _, _) = phase else { return }
        phase = .working("Installing the verified update…")
        model.installUpdate(bundlePath: path) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.phase = .failed(error)
            } else {
                self.cleanup()
                self.phase = .installed
            }
        }
    }

    // MARK: Preparation and verification

    private func cleanup() {
        if let directory = temporaryDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectory = nil
    }

    private func prepare(candidate url: URL) {
        cleanup()
        phase = .working("Preparing the update…")
        guard let teamID = UpdateVerifier.ownTeamID(), !teamID.isEmpty else {
            phase = .failed("The running app has no Developer ID Team ID, so an update cannot be verified. Nothing was changed. Use scripts/verify-release.sh and the manual steps in docs/UPDATES.md instead.")
            return
        }
        do {
            let prepared = try prepareCandidate(from: url)
            let verification = UpdateVerifier.verifyAppBundle(at: prepared, expectedTeamID: teamID)
            guard verification.valid else {
                cleanup()
                phase = .failed(verification.problem ?? "The update bundle could not be verified.")
                return
            }
            let current = UpdateVerifier.version(ofAppBundleAt: Bundle.main.bundleURL)
            guard AppVersion.isNewer(
                candidateShortVersion: verification.shortVersion,
                candidateBuild: verification.buildVersion,
                currentShortVersion: current?.shortVersion,
                currentBuild: current?.build
            ) else {
                cleanup()
                phase = .failed("The selected bundle is not newer than the installed app (\(currentVersionText)).")
                return
            }
            phase = .verified(path: prepared.path, shortVersion: verification.shortVersion, build: verification.buildVersion)
        } catch {
            cleanup()
            phase = .failed(error.localizedDescription)
        }
    }

    private func prepareCandidate(from url: URL) throws -> URL {
        let fileManager = FileManager.default
        if url.pathExtension.lowercased() == "app" {
            return url
        }
        let temp = fileManager.temporaryDirectory.appendingPathComponent("focuslock-update-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temp, withIntermediateDirectories: true)
        temporaryDirectory = temp
        let ext = url.pathExtension.lowercased()
        if ext == "zip" {
            try runTool("/usr/bin/ditto", ["-x", "-k", url.path, temp.path])
        } else if ext == "dmg" {
            let mount = temp.appendingPathComponent("mounted", isDirectory: true)
            try fileManager.createDirectory(at: mount, withIntermediateDirectories: true)
            try runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-mountpoint", mount.path, url.path])
            defer { _ = try? runTool("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
            guard let app = try findApp(in: mount) else {
                throw UpdateError.message("The disk image does not contain a FOCUS LOCK.app bundle.")
            }
            let extracted = temp.appendingPathComponent("extracted", isDirectory: true)
            try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
            try runTool("/usr/bin/ditto", [app.path, extracted.appendingPathComponent(app.lastPathComponent).path])
            guard let result = try findApp(in: extracted) else {
                throw UpdateError.message("The update could not be extracted from the disk image.")
            }
            return result
        } else {
            throw UpdateError.message("Choose a FOCUS LOCK.app bundle, a .zip archive or a .dmg disk image.")
        }
        guard let app = try findApp(in: temp) else {
            throw UpdateError.message("No .app bundle was found inside the selected file.")
        }
        return app
    }

    private func findApp(in directory: URL) throws -> URL? {
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return entries.first { $0.pathExtension.lowercased() == "app" }
    }

    private func runTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError.message("\(URL(fileURLWithPath: path).lastPathComponent) failed: \(output.isEmpty ? "exit code \(process.terminationStatus)" : String(output.suffix(400)))")
        }
    }
}
