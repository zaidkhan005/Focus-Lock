import Foundation
import FocusLockCore
import FocusLockXPC

/// Installs a verified update of the app bundle while the root daemon runs.
///
/// The candidate is verified again here (the daemon never trusts the app's
/// check alone), the current bundle is moved aside, and the verified copy is
/// moved into place. On any failure the old bundle is restored. The running
/// daemon and the active system extension processes are not replaced; the
/// release notes say when `scripts/install-daemon.sh` must be run again.
/// No network access is used.
enum UpdateInstaller {

    static let installPath = "/Applications/FOCUS LOCK.app"

    /// Returns nil on success, or a message that explains why nothing changed.
    static func install(candidate: URL, expectedTeamID: String) -> String? {
        let verification = UpdateVerifier.verifyAppBundle(at: candidate, expectedTeamID: expectedTeamID)
        guard verification.valid else {
            return verification.problem ?? "The update bundle could not be verified."
        }
        if let current = UpdateVerifier.version(ofAppBundleAt: URL(fileURLWithPath: installPath, isDirectory: true)),
           !AppVersion.isNewer(
               candidateShortVersion: verification.shortVersion,
               candidateBuild: verification.buildVersion,
               currentShortVersion: current.shortVersion,
               currentBuild: current.build
           ) {
            let installed = "\(current.shortVersion ?? "?") (build \(current.build.map(String.init) ?? "?"))"
            let selected = "\(verification.shortVersion ?? "?") (build \(verification.buildVersion.map(String.init) ?? "?"))"
            return "The selected bundle is not newer than the installed app: installed \(installed), selected \(selected)."
        }

        let fileManager = FileManager.default
        let destination = URL(fileURLWithPath: installPath, isDirectory: true)
        let applications = destination.deletingLastPathComponent()
        let staging = applications.appendingPathComponent(".FOCUS LOCK.app.new-\(UUID().uuidString)", isDirectory: true)
        let backup = applications.appendingPathComponent(".FOCUS LOCK.app.old-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.copyItem(at: candidate, to: staging)
            // Verify the copy that will actually be installed, so a change to
            // the original after the first check cannot slip through.
            let stagedCheck = UpdateVerifier.verifyAppBundle(at: staging, expectedTeamID: expectedTeamID)
            guard stagedCheck.valid else {
                try? fileManager.removeItem(at: staging)
                return stagedCheck.problem ?? "The copied update bundle could not be verified."
            }
            let hadExisting = fileManager.fileExists(atPath: destination.path)
            if hadExisting {
                try fileManager.moveItem(at: destination, to: backup)
            }
            do {
                try fileManager.moveItem(at: staging, to: destination)
            } catch {
                if hadExisting {
                    try? fileManager.moveItem(at: backup, to: destination)
                }
                try? fileManager.removeItem(at: staging)
                return "The update could not be moved into /Applications: \(error.localizedDescription)"
            }
            if hadExisting {
                try? fileManager.removeItem(at: backup)
            }
            return nil
        } catch {
            try? fileManager.removeItem(at: staging)
            return "The update could not be installed: \(error.localizedDescription)"
        }
    }
}
