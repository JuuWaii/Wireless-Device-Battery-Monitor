import AppKit
import CryptoKit
import Foundation

@main
struct UpdateInstallationTests {
    static func main() throws {
        let fixture = UpdateInstaller.fixtureIdentifier
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--apply-fixture",
           let pid = Int32(CommandLine.arguments[3]) {
            let ticket = URL(fileURLWithPath: CommandLine.arguments[2])
            let plan = try JSONDecoder().decode(UpdateInstaller.Transaction.self, from: Data(contentsOf: ticket))
            guard UpdateInstaller.waitForExit(pid) else { throw TestFailure.check }
            try UpdateInstaller.apply(plan, policy: .localFixture(key: CommandLine.arguments[4])) {
                UpdateInstaller.launch($0, receipt: $1, identifier: fixture)
            }
            return
        }
        let args = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        guard args.count == 5 else { exit(EXIT_FAILURE) }
        let (installed, validArchive, traversalArchive, linkArchive, expectedOld) = (args[0], args[1], args[2], args[3], args[4])
        let version = "99.0.0"
        func fixtureVersion(_ url: URL) -> String? { UpdateInstaller.version(of: url, identifier: fixture) }
        guard let old = UpdateInstaller.version(of: expectedOld), fixtureVersion(installed) == old else {
            throw TestFailure.check
        }
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = hex(key.publicKey.rawRepresentation)
        let policy = UpdateInstaller.SigningPolicy.localFixture(key: publicKey)
        let offer = try signedPackage(validArchive, version: version, current: old, with: key)
        let corrupted = UpdatePackage(version: version, size: offer.size, sha256: String(repeating: "0", count: 64), target: offer.target)
        try rejects { try UpdateInstaller.prepare(validArchive, package: corrupted, installed: installed, policy: policy) }
        for archive in [traversalArchive, linkArchive] {
            let invalid = try signedPackage(archive, version: version, current: old, with: key)
            try rejects { try UpdateInstaller.prepare(archive, package: invalid, installed: installed, policy: policy) }
        }
        try rejects {
            try UpdateInstaller.prepare(validArchive, package: offer, installed: expectedOld,
                                        policy: .release(team: "TESTTEAM00", key: publicKey))
        }
        guard fixtureVersion(installed) == old else { throw TestFailure.check }
        print("PASS update signature, package digest, unsafe ZIP entries and release signing checks")

        let corruptedStage = try UpdateInstaller.prepare(validArchive, package: offer, installed: installed, policy: policy)
        try Data("damaged".utf8).write(to: corruptedStage.archive)
        do {
            try UpdateInstaller.apply(corruptedStage, policy: policy) { _, _ in preconditionFailure("corrupt archive launched") }
            throw TestFailure.check
        } catch UpdateInstaller.Failure.metadata {}
        let stopped = try UpdateInstaller.prepare(validArchive, package: offer, installed: installed, policy: policy)
        do {
            try UpdateInstaller.apply(stopped, policy: policy, beforeSwap: { false }) { _, _ in
                preconditionFailure("unauthorized handoff launched")
            }
            throw TestFailure.check
        } catch UpdateInstaller.Failure.process {}
        guard fixtureVersion(installed) == old else { throw TestFailure.check }
        print("PASS helper rechecks staged archive and leaves the old app in place without commit")

        let interrupted = try UpdateInstaller.prepare(validArchive, package: offer, installed: installed, policy: policy)
        var swapped = false
        do {
            try UpdateInstaller.apply(interrupted, policy: policy) { bundle, _ in
                swapped = fixtureVersion(bundle) == version
                return false
            }
            throw TestFailure.check
        } catch UpdateInstaller.Failure.health {
            guard swapped, fixtureVersion(installed) == old else { throw TestFailure.check }
        }
        print("PASS launch failure rolls back after atomic swap")

        let plan = try UpdateInstaller.prepare(validArchive, package: offer, installed: installed, policy: policy)
        // The helper must recreate the app from the signed archive, even when the old staging copy is absent.
        try FileManager.default.removeItem(at: plan.candidate)
        defer {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: fixture)
            where running.bundleURL?.resolvingSymlinksInPath().path == installed.path {
                running.terminate()
            }
        }
        let oldProcess = Process()
        oldProcess.executableURL = URL(fileURLWithPath: "/bin/sleep")
        oldProcess.arguments = ["1"]
        try oldProcess.run()

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        helper.arguments = ["--apply-fixture", plan.ticket.path, String(oldProcess.processIdentifier), publicKey]
        try helper.run()
        Thread.sleep(forTimeInterval: 0.2)
        guard fixtureVersion(installed) == old else { throw TestFailure.check }
        oldProcess.waitUntilExit()
        helper.waitUntilExit()
        guard helper.terminationStatus == 0 else { throw TestFailure.check }
        guard fixtureVersion(installed) == version,
              !FileManager.default.fileExists(atPath: plan.directory.path) else { throw TestFailure.check }
        print("PASS local signed update to \(version), LaunchServices start, launch receipt and cleanup")
    }

    private enum TestFailure: Error { case check }

    private static func rejects(_ action: () throws -> UpdateInstaller.Transaction) throws {
        do {
            _ = try action()
            throw TestFailure.check
        } catch is UpdateInstaller.Failure {
            return
        }
    }

    private static func signedPackage(_ archive: URL, version: String, current: String,
                                      with key: Curve25519.Signing.PrivateKey) throws -> UpdatePackage {
        let bytes = try Data(contentsOf: archive)
        let package = UpdatePackage(version: version, size: UInt64(bytes.count),
                                    sha256: hex(Data(SHA256.hash(data: bytes))), target: "universal-apple-darwin")
        let manifest = try JSONEncoder().encode(package)
        let envelope = try JSONSerialization.data(withJSONObject: [
            "manifest": String(decoding: manifest, as: UTF8.self), "signature": hex(try key.signature(for: manifest))
        ])
        let release = try JSONSerialization.data(withJSONObject: [
            "tag_name": "macos-v\(version)",
            "assets": [["name": "WirelessDeviceBatteryMonitor-macOS-v\(version).zip"]],
            "body": "<!-- gpui-update-manifest\n" + String(decoding: envelope, as: UTF8.self) + "\n-->"
        ])
        let result = Updates.signedOffer(release, version: current, key: hex(key.publicKey.rawRepresentation))
        guard result.status == .available(version), let accepted = result.package else { throw TestFailure.check }
        return accepted
    }

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
