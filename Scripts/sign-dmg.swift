#!/usr/bin/env swift
import Foundation
import CryptoKit

func sha256File(at url: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
}

func usage() -> Never {
    fputs("""
    Usage:
      sign-dmg.swift keygen <private-key-path>
      sign-dmg.swift sign <private-key-path> <dmg-path> <sig-output-path>
      sign-dmg.swift verify <public-key-base64> <dmg-path> <sig-path>
    \n
    """, stderr)
    exit(1)
}

let args = CommandLine.arguments
guard args.count >= 2 else { usage() }

do {
    switch args[1] {
    case "keygen":
        guard args.count == 3 else { usage() }
        let keyURL = URL(fileURLWithPath: args[2])
        let fm = FileManager.default
        if fm.fileExists(atPath: keyURL.path) {
            fputs("Error: key file already exists at \(keyURL.path)\n", stderr)
            exit(1)
        }
        let dirURL = keyURL.deletingLastPathComponent()
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let privateKey = Curve25519.Signing.PrivateKey()
        let privB64 = privateKey.rawRepresentation.base64EncodedString() + "\n"
        let pubB64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        try privB64.write(to: keyURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        print(pubB64)

    case "sign":
        guard args.count == 5 else { usage() }
        let keyURL = URL(fileURLWithPath: args[2])
        let dmgURL = URL(fileURLWithPath: args[3])
        let sigURL = URL(fileURLWithPath: args[4])

        let privB64 = try String(contentsOf: keyURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let privRaw = Data(base64Encoded: privB64) else {
            fputs("Error: invalid Base64 private key\n", stderr)
            exit(1)
        }
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: privRaw)
        let digest = try sha256File(at: dmgURL)
        let signature = try privateKey.signature(for: digest)
        let sigB64 = signature.base64EncodedString() + "\n"
        try sigB64.write(to: sigURL, atomically: true, encoding: .utf8)
        print(privateKey.publicKey.rawRepresentation.base64EncodedString())

    case "verify":
        guard args.count == 5 else { usage() }
        let pubB64 = args[2].trimmingCharacters(in: .whitespacesAndNewlines)
        let dmgURL = URL(fileURLWithPath: args[3])
        let sigURL = URL(fileURLWithPath: args[4])

        guard let pubRaw = Data(base64Encoded: pubB64) else {
            fputs("Error: invalid Base64 public key\n", stderr)
            exit(1)
        }
        let sigB64 = try String(contentsOf: sigURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sigRaw = Data(base64Encoded: sigB64) else {
            fputs("Error: invalid Base64 signature\n", stderr)
            exit(1)
        }
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: pubRaw)
        let digest = try sha256File(at: dmgURL)
        if publicKey.isValidSignature(sigRaw, for: digest) {
            print("SIGNATURE_VALID")
            exit(0)
        } else {
            fputs("SIGNATURE_INVALID\n", stderr)
            exit(2)
        }

    default:
        usage()
    }
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
