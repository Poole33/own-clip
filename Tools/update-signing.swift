import CryptoKit
import Darwin
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
    fputs("Usage: swift update-signing.swift new-key|public-key <key-file> | sign <key-file> <zip> <signature>\n", stderr)
    exit(2)
}

let keyFile = URL(fileURLWithPath: arguments[1])
do {
    switch (arguments[0], arguments.count) {
    case ("new-key", 2):
        umask(0o077)
        try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let key = Curve25519.Signing.PrivateKey()
        try key.rawRepresentation.write(to: keyFile, options: .withoutOverwriting)
    case ("public-key", 2):
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyFile))
        print(key.publicKey.rawRepresentation.base64EncodedString())
    case ("sign", 4):
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyFile))
        let archive = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
        let signature = try key.signature(for: archive)
        try signature.write(to: URL(fileURLWithPath: arguments[3]), options: .atomic)
    default:
        exit(2)
    }
} catch {
    fputs("Update signing failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
