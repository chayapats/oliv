// Will an installed OLIV accept this update? Reads the feed the way Sparkle
// does and checks the disk image against the public key inside the app.
//   swift scripts/check_appcast.swift appcast.xml OLIV-X.Y.Z.dmg PUBLIC_KEY VERSION BUILD INSTALLED_BUILD
// PUBLIC_KEY "-" leaves the signature out (a dry run signs with a throwaway key).
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 7, let image = FileManager.default.contents(atPath: arguments[2]) else {
    print("usage: check_appcast.swift appcast.xml OLIV-X.Y.Z.dmg PUBLIC_KEY VERSION BUILD INSTALLED_BUILD"); exit(2)
}
let (publicKey, version, build, installed) = (arguments[3], arguments[4], arguments[5], arguments[6])
let sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
var problems: [String] = []
func expect(_ condition: Bool, _ problem: String) { if !condition { problems.append(problem) } }

guard let feed = try? XMLDocument(contentsOf: URL(fileURLWithPath: arguments[1])),
      let items = try? feed.nodes(forXPath: "/rss/channel/item"), items.count == 1, let item = items[0] as? XMLElement,
      let enclosure = item.elements(forName: "enclosure").first else {
    print("PROBLEM  the feed does not hold exactly one update with a file"); exit(1)
}
func value(_ name: String) -> String { item.elements(forLocalName: name, uri: sparkle).first?.stringValue ?? "" }
expect(value("version") == build, "build in the feed is '\(value("version"))', expected \(build)")
expect(value("shortVersionString") == version, "version in the feed is '\(value("shortVersionString"))', expected \(version)")
expect(build.compare(installed, options: .numeric) == .orderedDescending, "build \(build) is not above \(installed): installed copies would not see it")
expect(value("minimumSystemVersion") == "14.0", "minimum macOS in the feed is '\(value("minimumSystemVersion"))', not 14.0")
let address = enclosure.attribute(forName: "url")?.stringValue ?? ""
expect(address == "https://github.com/chayapats/oliv/releases/download/v\(version)/OLIV-\(version).dmg", "wrong download address: \(address)")
expect(enclosure.attribute(forName: "length")?.stringValue == String(image.count), "the length in the feed is not the size of the disk image (\(image.count))")
let signature = enclosure.attribute(forLocalName: "edSignature", uri: sparkle)?.stringValue ?? ""
if publicKey == "-" { print("note     the signature was not checked") }
else if let key = Data(base64Encoded: publicKey), let signed = Data(base64Encoded: signature),
   let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: key) {
    expect(verifier.isValidSignature(signed, for: image), "the signature does not match the key inside the installed app")
} else { problems.append("the signature or the key cannot be read") }
expect(!(item.elements(forName: "description").first?.stringValue ?? "").isEmpty, "no release notes in the feed")

for problem in problems { print("PROBLEM  \(problem)") }
if problems.isEmpty { print("Update feed check passed: build \(installed) would update to \(version) (\(build))") }
exit(problems.isEmpty ? 0 : 1)
