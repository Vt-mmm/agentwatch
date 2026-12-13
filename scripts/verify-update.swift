import Foundation
import CryptoKit

// Verify with the key embedded in existing installations; never export the private key.
//   verify-update.swift <public-key> <signature> <archive>
//   verify-update.swift <public-key> --feed <appcast.xml>
// A signed feed (sign_update, Sparkle >= 2.9) ends with
//   <!-- sparkle-signatures:\nedSignature: <b64>\nlength: <n>\n-->
// and the signature covers exactly the first <n> bytes, which must be
// everything before that trailer.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let key = Data(base64Encoded: arguments[1]) else {
    fail("Usage: verify-update.swift <public-key> <signature> <archive> | <public-key> --feed <appcast.xml>")
}
let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)

if arguments[2] == "--feed" {
    let data = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
    let marker = Data("<!-- sparkle-signatures:".utf8)
    guard let start = data.range(of: marker, options: .backwards)?.lowerBound,
          let trailer = String(data: data[start...], encoding: .utf8) else {
        fail("Feed is not signed: no sparkle-signatures trailer")
    }
    let lines = trailer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard lines.count == 4, lines[3] == "-->",
          lines[1].hasPrefix("edSignature: "), lines[2].hasPrefix("length: "),
          let signature = Data(base64Encoded: String(lines[1].dropFirst("edSignature: ".count))),
          let length = Int(lines[2].dropFirst("length: ".count)) else {
        fail("Feed signature trailer is malformed")
    }
    guard length == start - data.startIndex else { fail("Feed signature does not cover the whole feed") }
    guard publicKey.isValidSignature(signature, for: data[data.startIndex..<start]) else {
        fail("Feed signature does not match the installed public key")
    }
    print("Feed signature verified against the application public key")
    exit(0)
}

guard let signature = Data(base64Encoded: arguments[2]) else { fail("Signature is not base64") }
let data = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
guard publicKey.isValidSignature(signature, for: data) else {
    fail("Update signature does not match the installed public key")
}
print("Update signature verified against the application public key")
