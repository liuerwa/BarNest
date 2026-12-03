import CryptoKit
import Foundation
import Darwin

// Run from the repository root. Only the public key belongs in source control.
umask(0o077)
let files = FileManager.default
let directory = files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BarNestRelease", isDirectory: true)
let secret = directory.appendingPathComponent("ed25519.key")
let publicFile = URL(fileURLWithPath: "Resources/UpdatePublicKey")
func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }
if CommandLine.arguments.dropFirst() == ["--init"] {
    guard !files.fileExists(atPath: publicFile.path), !files.fileExists(atPath: secret.path) else { fail("Key already exists; refusing to replace it.") }
    try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: secret, options: .withoutOverwriting)
    try key.publicKey.rawRepresentation.write(to: publicFile, options: .withoutOverwriting)
    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: publicFile.path)
} else {
    guard CommandLine.arguments.count == 2 else { fail("Usage: sign-release.swift [--init|archive.zip]") }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: secret))
    guard try Data(contentsOf: publicFile) == key.publicKey.rawRepresentation else { fail("Signing key does not match embedded public key.") }
    let archive = URL(fileURLWithPath: CommandLine.arguments[1])
    let signature = try key.signature(for: Data(contentsOf: archive, options: .mappedIfSafe))
    try signature.write(to: archive.appendingPathExtension("sig"))
    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: archive.appendingPathExtension("sig").path)
}
