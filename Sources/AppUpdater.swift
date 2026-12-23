import Foundation
import AppKit
import CryptoKit

struct AppUpdateInfo: Equatable, Sendable {
    let version: String
    let downloadURL: URL?
    let signatureURL: URL?
    let releasePageURL: URL
}

enum AppUpdaterError: LocalizedError {
    case invalidAppBundle
    case missingSignature
    case invalidSignature
    case mountFailed(String)
    case appNotFoundInDMG
    case copyFailed(String)
    case swapFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidAppBundle:
            return "Could not locate ClutchBar.app bundle."
        case .missingSignature:
            return "Update rejected: missing Ed25519 signature (.dmg.sig)."
        case .invalidSignature:
            return "Update rejected: cryptographic signature verification failed."
        case .mountFailed(let msg):
            return msg.isEmpty ? "Failed to mount update DMG." : "Failed to mount DMG: \(msg)"
        case .appNotFoundInDMG:
            return "Update image does not contain a valid ClutchBar.app."
        case .copyFailed(let msg):
            return msg.isEmpty ? "Failed to extract ClutchBar.app." : "Failed to extract app: \(msg)"
        case .swapFailed(let msg):
            return msg.isEmpty ? "Failed to replace ClutchBar.app." : msg
        }
    }
}

enum AppUpdater {
    static let repoSlug = "kkossa/clutchbar"
    /// Ed25519 public key (Base64 raw 32 bytes) used to verify every downloaded DMG before mounting.
    static let updatePublicKeyBase64 = "rgnP3OJXqjHQo6rsuF/3yyzrVp+AdV+cPyDkwejlfp4="
    private static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
    private static let allowedDownloadPrefix = "https://github.com/\(repoSlug)/"

    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "1.0.0"
    }

    /// Compares semantic versions like "v1.2.0" vs "1.1.9".
    static func isVersion(_ remote: String, newerThan current: String) -> Bool {
        let r = parseVersionParts(remote)
        let c = parseVersionParts(current)
        guard !r.isEmpty, !c.isEmpty else { return false }
        let count = max(r.count, c.count)
        for i in 0..<count {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }

    private static func parseVersionParts(_ raw: String) -> [Int] {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip any pre-release/build suffix (e.g. "1.2.0-beta1")
        if let dash = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dash])
        }
        if let plus = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plus])
        }
        let parts = cleaned.split(separator: ".").compactMap { Int($0) }
        return parts
    }

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]?

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    static func checkLatestRelease() async -> AppUpdateInfo? {
        var request = URLRequest(url: latestReleaseAPI)
        request.timeoutInterval = 8.0
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClutchBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            return nil
        }

        if release.draft == true || release.prerelease == true {
            return nil
        }

        let remoteVersion = release.tag_name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard isVersion(remoteVersion, newerThan: currentVersion) else {
            return nil
        }

        guard let pageURL = URL(string: release.html_url),
              release.html_url.hasPrefix(allowedDownloadPrefix) else {
            return nil
        }

        let assets = release.assets ?? []
        let dmgAsset = assets.first(where: { $0.name.lowercased().hasSuffix("-arm64.dmg") })
            ?? assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })

        let downloadURL: URL?
        let signatureURL: URL?
        if let dmgAsset,
           dmgAsset.browser_download_url.hasPrefix(allowedDownloadPrefix),
           let parsed = URL(string: dmgAsset.browser_download_url) {
            downloadURL = parsed
            let expectedSigName = dmgAsset.name + ".sig"
            if let sigAsset = assets.first(where: { $0.name.caseInsensitiveCompare(expectedSigName) == .orderedSame }),
               sigAsset.browser_download_url.hasPrefix(allowedDownloadPrefix),
               let parsedSig = URL(string: sigAsset.browser_download_url) {
                signatureURL = parsedSig
            } else {
                signatureURL = nil
            }
        } else {
            downloadURL = nil
            signatureURL = nil
        }

        return AppUpdateInfo(
            version: remoteVersion,
            downloadURL: downloadURL,
            signatureURL: signatureURL,
            releasePageURL: pageURL
        )
    }

    static func verifyDMGSignature(dmgURL: URL, signatureBase64: String) throws {
        guard let pubRaw = Data(base64Encoded: updatePublicKeyBase64),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else {
            throw AppUpdaterError.invalidSignature
        }
        let cleanedSig = signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sigRaw = Data(base64Encoded: cleanedSig), sigRaw.count == 64 else {
            throw AppUpdaterError.invalidSignature
        }

        let handle = try FileHandle(forReadingFrom: dmgURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = Data(hasher.finalize())

        guard publicKey.isValidSignature(sigRaw, for: digest) else {
            throw AppUpdaterError.invalidSignature
        }
    }

    static func downloadAndStageApp(
        from dmgURL: URL,
        signatureURL: URL,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> (stagedAppURL: URL, tempDirURL: URL) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("clutchbar-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        do {
            onStatus("Downloading update…")
            var sigReq = URLRequest(url: signatureURL)
            sigReq.timeoutInterval = 20.0
            sigReq.cachePolicy = .reloadIgnoringLocalCacheData
            sigReq.setValue("ClutchBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (sigData, sigResp) = try await URLSession.shared.data(for: sigReq)
            guard let sigHttp = sigResp as? HTTPURLResponse,
                  (200...299).contains(sigHttp.statusCode),
                  sigData.count <= 1024 else {
                throw AppUpdaterError.missingSignature
            }
            let sigText = String(decoding: sigData, as: UTF8.self)

            var req = URLRequest(url: dmgURL)
            req.timeoutInterval = 120.0
            req.setValue("ClutchBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let (downloadedTmp, response) = try await URLSession.shared.download(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw AppUpdaterError.mountFailed("Download failed (HTTP \(http.statusCode)).")
            }

            let dmgPath = tempDir.appendingPathComponent("ClutchBar.dmg")
            try fm.moveItem(at: downloadedTmp, to: dmgPath)

            onStatus("Verifying signature…")
            try verifyDMGSignature(dmgURL: dmgPath, signatureBase64: sigText)

            onStatus("Extracting ClutchBar…")
            let mountDir = tempDir.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)

            let attach = runTool("/usr/bin/hdiutil", arguments: [
                "attach", "-nobrowse", "-readonly", "-mountpoint", mountDir.path, dmgPath.path
            ])
            guard attach.code == 0 else {
                throw AppUpdaterError.mountFailed(attach.output)
            }
            defer {
                _ = runTool("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-force"])
            }

            let mountedApp = mountDir.appendingPathComponent("ClutchBar.app")
            let mountedBin = mountedApp.appendingPathComponent("Contents/MacOS/clutchbar-menu")
            guard fm.isExecutableFile(atPath: mountedBin.path) else {
                throw AppUpdaterError.appNotFoundInDMG
            }

            let stagedApp = tempDir.appendingPathComponent("ClutchBar.app")
            let ditto = runTool("/usr/bin/ditto", arguments: [mountedApp.path, stagedApp.path])
            guard ditto.code == 0 else {
                throw AppUpdaterError.copyFailed(ditto.output)
            }

            _ = runTool("/usr/bin/xattr", arguments: ["-cr", stagedApp.path])
            try? fm.removeItem(at: dmgPath)
            return (stagedApp, tempDir)
        } catch {
            try? fm.removeItem(at: tempDir)
            throw error
        }
    }

    static func launchSwapAndRelaunch(
        stagedAppURL: URL,
        tempDirURL: URL,
        targetAppURL: URL
    ) throws {
        guard targetAppURL.pathExtension == "app" else {
            throw AppUpdaterError.invalidAppBundle
        }

        let fm = FileManager.default
        let parentDir = targetAppURL.deletingLastPathComponent()
        let isWritable = fm.isWritableFile(atPath: targetAppURL.path) && fm.isWritableFile(atPath: parentDir.path)
        let myPid = ProcessInfo.processInfo.processIdentifier

        let swapScriptURL = tempDirURL.appendingPathComponent("swap.sh")
        let swapScript = """
        #!/bin/bash
        set -euo pipefail
        OLD_PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        TMP_DIR="$4"
        trap 'rm -rf "$TMP_DIR"' EXIT
        for _ in {1..100}; do
          kill -0 "$OLD_PID" 2>/dev/null || break
          /bin/sleep 0.1
        done
        BACKUP_APP="${TARGET_APP}.backup-$$"
        mv "$TARGET_APP" "$BACKUP_APP"
        if mv "$NEW_APP" "$TARGET_APP"; then
          rm -rf "$BACKUP_APP"
        else
          mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
          exit 1
        fi
        /usr/bin/open -n "$TARGET_APP"
        """

        try swapScript.write(to: swapScriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: swapScriptURL.path)

        if isWritable {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [
                swapScriptURL.path,
                "\(myPid)",
                stagedAppURL.path,
                targetAppURL.path,
                tempDirURL.path
            ]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } else {
            // App bundle is owned by root (non-writable by user): elevate only for atomic replacement
            let adminScriptURL = tempDirURL.appendingPathComponent("swap-admin.sh")
            let adminScript = """
            #!/bin/bash
            set -euo pipefail
            NEW_APP="$1"
            TARGET_APP="$2"
            OWNER="$3"
            BACKUP_APP="${TARGET_APP}.backup-$$"
            mv "$TARGET_APP" "$BACKUP_APP"
            if mv "$NEW_APP" "$TARGET_APP"; then
              chown -R "${OWNER}:staff" "$TARGET_APP" 2>/dev/null || true
              rm -rf "$BACKUP_APP"
            else
              mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
              exit 1
            fi
            """
            try adminScript.write(to: adminScriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adminScriptURL.path)

            let appleScript = """
            on run argv
                set sPath to item 1 of argv
                set newApp to item 2 of argv
                set targetApp to item 3 of argv
                set ownerName to item 4 of argv
                do shell script "/bin/bash " & quoted form of sPath & " " & quoted form of newApp & " " & quoted form of targetApp & " " & quoted form of ownerName with administrator privileges with prompt "ClutchBar needs administrator privileges to replace the application in /Applications."
            end run
            """

            let res = runTool("/usr/bin/osascript", arguments: [
                "-e", appleScript, "--",
                adminScriptURL.path,
                stagedAppURL.path,
                targetAppURL.path,
                NSUserName()
            ])
            guard res.code == 0 else {
                try? fm.removeItem(at: tempDirURL)
                throw AppUpdaterError.swapFailed(res.output)
            }

            // Relaunch after elevated replacement and clean up tempDir
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/bash")
            relaunch.arguments = [
                "-c",
                "for _ in {1..100}; do kill -0 \"$1\" 2>/dev/null || break; /bin/sleep 0.1; done; rm -rf \"$2\"; /usr/bin/open -n \"$3\"",
                "--",
                "\(myPid)",
                tempDirURL.path,
                targetAppURL.path
            ]
            relaunch.standardInput = FileHandle.nullDevice
            relaunch.standardOutput = FileHandle.nullDevice
            relaunch.standardError = FileHandle.nullDevice
            try relaunch.run()
        }
    }

    private static func runTool(_ path: String, arguments: [String]) -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
