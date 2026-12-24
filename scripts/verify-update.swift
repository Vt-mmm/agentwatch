import Foundation
import CryptoKit

// Verify with the key embedded in existing installations; never export the private key.
// An archive's signature is given; an appcast (.xml) carries its own in a closing
// comment, over everything before that comment, as Sparkle 2.9+ reads it.
func appcastParts(_ feed: Data) -> (content: Data, signature: Data)? {
    guard let start = feed.range(of: Data("<!-- sparkle-signatures:\n".utf8), options: .backwards),
          let end = feed.range(of: Data("-->".utf8), in: start.upperBound..<feed.endIndex),
          let block = String(data: feed[start.upperBound..<end.lowerBound], encoding: .utf8) else { return nil }
    let fields = Dictionary(block.split(separator: "\n").compactMap { line -> (String, String)? in
        let parts = line.split(separator: ":", maxSplits: 1)
        return parts.count == 2 ? (String(parts[0]), parts[1].trimmingCharacters(in: .whitespaces)) : nil
    }, uniquingKeysWith: { $1 })
    let content = Data(feed[feed.startIndex..<start.lowerBound])
    guard let signature = Data(base64Encoded: fields["edSignature"] ?? ""), fields["length"] == String(content.count) else { return nil }
    return (content, signature)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4, let key = Data(base64Encoded: arguments[1]) else {
    fail("Usage: verify-update.swift <public-key> <signature> <archive> | <public-key> <appcast.xml>")
}
let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)
let file = try Data(contentsOf: URL(fileURLWithPath: arguments.last!))
let parts = arguments.count == 3 ? appcastParts(file) : Data(base64Encoded: arguments[2]).map { (content: file, signature: $0) }
guard let parts, publicKey.isValidSignature(parts.signature, for: parts.content) else {
    fail("Update signature does not match the installed public key")
}
print("Update signature verified against the application public key")
