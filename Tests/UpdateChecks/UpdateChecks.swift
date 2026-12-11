import AppKit

@main
struct UpdateChecks {
    static func main() throws {
        let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard paths.count == 3, let first = Bundle(url: paths[0]), let legacy = Bundle(url: paths[2]) else {
            throw UpdateError("Missing signing test fixtures")
        }
        try ReleaseChannel.verifySigningIdentity(of: paths[1], current: first)
        print("PASS updater accepts a changed binary with the original certificate")
        do {
            try ReleaseChannel.verifySigningIdentity(of: paths[2], current: first)
            throw UpdateError("Updater accepted a different signing identity")
        } catch let error as UpdateError {
            guard error.localizedDescription.contains("签名身份发生变化") else { throw error }
        }
        print("PASS updater rejects replacement by an ad-hoc identity")
        try ReleaseChannel.verifySigningIdentity(of: paths[0], current: legacy)
        print("PASS legacy ad-hoc installation can migrate to the persistent certificate")
    }
}
