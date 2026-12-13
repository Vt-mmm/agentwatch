import Foundation
import CryptoKit

// Signs Agent Watch for Windows releases (SEC1 T7). The private key stays
// outside the repository, by default in
//   ~/.config/agentwatch-signing/windows-release-ed25519.key
// (base64 of the 32-byte Ed25519 seed, mode 0600). Nothing here uploads.
//
//   swift scripts/sign-windows-release.swift keygen [<key-file>]
//       Once, at deployment: creates the key (refuses to overwrite) and
//       prints the public key for ReleaseSigning.PublicKey and install.ps1.
//   swift scripts/sign-windows-release.swift sign <tag> <SHA256SUMS> [<key-file>]
//       Writes <SHA256SUMS>.sig after checking the key matches the public key
//       committed in windows/src/AgentWatch.Core/ReleaseSigning.cs.
//   swift scripts/sign-windows-release.swift verify <public-key> <tag> <SHA256SUMS> <SHA256SUMS.sig>
//
// The signature covers "agentwatch-windows-release\n" + tag + "\n" + SHA256SUMS.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let home = FileManager.default.homeDirectoryForCurrentUser
let defaultKey = home.appendingPathComponent(".config/agentwatch-signing/windows-release-ed25519.key").path
// realpath() of the deepest existing ancestor, plus the rest: /tmp and
// /private/tmp (or any symlinked folder) compare equal even before the file exists.
func canonical(_ path: String) -> String {
    var head = URL(fileURLWithPath: path).standardizedFileURL.path
    var tail: [String] = []
    while true {
        if let real = realpath(head, nil) {
            defer { free(real) }
            return ([String(cString: real)] + tail.reversed()).joined(separator: "/")
        }
        guard head != "/" else { return path }
        tail.append((head as NSString).lastPathComponent)
        head = (head as NSString).deletingLastPathComponent
    }
}

let repository = canonical(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().path)

func message(tag: String, sums: Data) -> Data {
    guard tag.range(of: #"^windows-v\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else { fail("Tag must look like windows-v1.2.3") }
    return Data("agentwatch-windows-release\n\(tag)\n".utf8) + sums
}

func outsideRepository(_ path: String) -> String {
    let resolved = canonical(path)
    if resolved == repository || resolved.hasPrefix(repository + "/") { fail("Keep the release key outside the repository: \(resolved)") }
    return resolved
}

func loadKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    let path = outsideRepository(path)
    var info = stat()
    guard lstat(path, &info) == 0 else { fail("No release key at \(path)") }
    guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0 else { fail("\(path) must be a regular file readable only by you (chmod 600)") }
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let seed = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), seed.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { fail("\(path) is not a base64 Ed25519 seed") }
    return key
}

func committedPublicKey() -> String {
    let file = repository + "/windows/src/AgentWatch.Core/ReleaseSigning.cs"
    guard let source = try? String(contentsOfFile: file, encoding: .utf8),
          let match = source.range(of: #"public const string PublicKey = "[^"]*";"#, options: .regularExpression) else { fail("Cannot read the public key in \(file)") }
    return String(source[match]).components(separatedBy: "\"")[1]
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "keygen" where arguments.count <= 2:
    let path = outsideRepository(arguments.count == 2 ? arguments[1] : defaultKey)
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) exists; never replace the release key (installed apps trust it)") }
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8), attributes: [.posixPermissions: 0o600]) else { fail("Cannot write \(path)") }
    print("Created \(path). Back it up offline. Public key for ReleaseSigning.PublicKey and install.ps1:")
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count == 3 || arguments.count == 4:
    let key = loadKey(arguments.count == 4 ? arguments[3] : defaultKey)
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    guard publicKey == committedPublicKey() else { fail("This key (\(publicKey)) is not the public key committed in ReleaseSigning.cs") }
    guard let sums = FileManager.default.contents(atPath: arguments[2]) else { fail("Cannot read \(arguments[2])") }
    let signed = message(tag: arguments[1], sums: sums)
    let signature = try key.signature(for: signed)
    guard key.publicKey.isValidSignature(signature, for: signed) else { fail("Signature does not verify") }
    let output = arguments[2] + ".sig"
    try Data((signature.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: output))
    print("Wrote \(output) for \(arguments[1]). Upload it to the draft release, then publish the release.")
case "verify" where arguments.count == 5:
    guard let keyData = Data(base64Encoded: arguments[1]), let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { fail("Bad public key") }
    guard let sums = FileManager.default.contents(atPath: arguments[3]),
          let text = try? String(contentsOfFile: arguments[4], encoding: .ascii),
          let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { fail("Cannot read SHA256SUMS or its signature") }
    guard publicKey.isValidSignature(signature, for: message(tag: arguments[2], sums: sums)) else { fail("Signature does not match") }
    print("SHA256SUMS signature verified for \(arguments[2])")
default:
    fail("Usage: sign-windows-release.swift keygen [<key-file>] | sign <tag> <SHA256SUMS> [<key-file>] | verify <public-key> <tag> <SHA256SUMS> <SHA256SUMS.sig>")
}
