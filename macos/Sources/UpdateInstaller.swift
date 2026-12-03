import AppKit
import CryptoKit
import Darwin
import Foundation

enum UpdateInstaller {
    static let identifier = "local.wdbm.macos"
    static let fixtureIdentifier = "local.wdbm.macos.update-fixture"
    private static let prefix = ".wdbm-update-"
    private static let executable = "Contents/MacOS/WirelessDeviceBatteryMonitor"
    private static let archiveLimit = 96 * 1024 * 1024

    enum SigningPolicy: Sendable {
        case release(team: String, key: String)
        case localFixture(key: String)

        var identifier: String {
            switch self {
            case .release: UpdateInstaller.identifier
            case .localFixture: UpdateInstaller.fixtureIdentifier
            }
        }

        var key: String {
            switch self {
            case let .release(_, key), let .localFixture(key): key
            }
        }
    }

    enum Failure: Error {
        case metadata, archive, signature, location, process, health, rollback
    }

    struct Transaction: Codable, Sendable {
        let directory: URL
        let installed: URL
        let package: UpdatePackage

        var version: String { package.version }
        var archive: URL { directory.appendingPathComponent("verified.zip") }
        var candidate: URL { directory.appendingPathComponent("Payload.app") }
        var ticket: URL { directory.appendingPathComponent("transaction.json") }
        var receipt: URL { directory.appendingPathComponent("launched") }
    }

    static func download(_ package: UpdatePackage, mirrors: [String],
                         progress: @Sendable (Double) async -> Void) async throws -> URL {
        var failure: any Error = Failure.process
        for route in UpdateTransport.routes(for: Updates.packageURL(package), mirrors: mirrors) {
            try Task.checkCancellation()
            await progress(0)
            do {
                return try await UpdateTransport.download(package, from: route, progress: progress)
            } catch {
                failure = error
            }
        }
        try Task.checkCancellation()
        throw failure
    }

    static func prepare(_ archive: URL, package: UpdatePackage, installed: URL, policy: SigningPolicy) throws -> Transaction {
        let installed = installed.resolvingSymlinksInPath()
        let manager = FileManager.default
        guard let version = version(of: installed, identifier: policy.identifier), isNewer(package.version, than: version),
              manager.isWritableFile(atPath: installed.deletingLastPathComponent().path) else { throw Failure.location }
        try validate(installed, version: version, policy: policy)
        let data = try verifiedArchive(archive, package: package, policy: policy)
        let directory = installed.deletingLastPathComponent().appendingPathComponent(prefix + UUID().uuidString)
        let transaction = Transaction(directory: directory, installed: installed, package: package)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try data.write(to: transaction.archive, options: .atomic)
            try extractCandidate(data, transaction: transaction, policy: policy)
            try JSONEncoder().encode(transaction).write(to: transaction.ticket, options: .atomic)
            return transaction
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    private static func verifiedArchive(_ archive: URL, package: UpdatePackage, policy: SigningPolicy) throws -> Data {
        guard let proof = package.proof, Updates.authenticatedPackage(proof, key: policy.key) == package else {
            throw Failure.metadata
        }
        let size = try archive.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let fileSize = size.fileSize, fileSize > 0, fileSize <= archiveLimit,
              UInt64(fileSize) == package.size, package.target == "universal-apple-darwin" else { throw Failure.metadata }
        let data = try Data(contentsOf: archive)
        guard UInt64(data.count) == package.size else { throw Failure.metadata }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest.caseInsensitiveCompare(package.sha256) == .orderedSame else { throw Failure.archive }
        return data
    }

    private static func extractCandidate(_ data: Data, transaction: Transaction, policy: SigningPolicy) throws {
        let root = try ZIPContents.bundleName(in: data)
        let manager = FileManager.default
        let scratch = transaction.directory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: scratch) }
        let safeCopy = scratch.appendingPathComponent("payload.zip")
        try data.write(to: safeCopy, options: .atomic)
        let extraction = scratch.appendingPathComponent("unpacked")
        guard run("/usr/bin/ditto", ["-x", "-k", safeCopy.path, extraction.path]) else { throw Failure.archive }
        let source = extraction.appendingPathComponent(root)
        try validate(source, version: transaction.version, policy: policy)
        if manager.fileExists(atPath: transaction.candidate.path) {
            try manager.removeItem(at: transaction.candidate)
        }
        try manager.moveItem(at: source, to: transaction.candidate)
    }

    static func apply(_ transaction: Transaction, policy: SigningPolicy, beforeSwap: () -> Bool = { true },
                      launch: (URL, URL) -> Bool) throws {
        guard isTransactionLocation(transaction) else { throw Failure.location }
        let lock = try acquireLock(near: transaction.installed)
        defer { close(lock) }
        guard let old = version(of: transaction.installed, identifier: policy.identifier),
              isNewer(transaction.version, than: old) else { throw Failure.location }
        try validate(transaction.installed, version: old, policy: policy)
        let data = try verifiedArchive(transaction.archive, package: transaction.package, policy: policy)
        try extractCandidate(data, transaction: transaction, policy: policy)
        guard run(transaction.candidate.appendingPathComponent(executable).path,
                  ["--update-health-check", transaction.version], timeout: 8) else { throw Failure.health }
        guard beforeSwap() else { throw Failure.process }
        try swap(transaction.candidate, transaction.installed)
        if !launch(transaction.installed, transaction.receipt) {
            do { try swap(transaction.candidate, transaction.installed) }
            catch { throw Failure.rollback }
            throw Failure.health
        }
        try? FileManager.default.removeItem(at: transaction.directory)
    }

    static func launch(_ app: URL, receipt: URL, identifier: String = UpdateInstaller.identifier, after seconds: TimeInterval = 12) -> Bool {
        let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).map(\.processIdentifier))
        try? FileManager.default.removeItem(at: receipt)
        guard run("/usr/bin/open", ["-n", app.path, "--args", "--update-launch", receipt.path]) else { return false }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let result = try? String(contentsOf: receipt, encoding: .utf8),
               result == version(of: app, identifier: identifier) { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        where !existing.contains(running.processIdentifier) && running.bundleURL?.resolvingSymlinksInPath().path == app.path {
            running.terminate()
        }
        return false
    }

    static func acknowledgeLaunch(_ file: URL, from app: URL, policy: SigningPolicy?) -> ReleaseNotes? {
        let bundleIdentifier = policy?.identifier ?? fixtureIdentifier
        let directory = file.deletingLastPathComponent()
        guard file.lastPathComponent == "launched", directory.lastPathComponent.hasPrefix(prefix),
              directory.deletingLastPathComponent().resolvingSymlinksInPath().path == app.deletingLastPathComponent().resolvingSymlinksInPath().path,
              let receipt = try? Data(contentsOf: directory.appendingPathComponent("transaction.json")),
              let plan = try? JSONDecoder().decode(Transaction.self, from: receipt), isTransactionLocation(plan),
              plan.installed.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path,
              version(of: app, identifier: bundleIdentifier) == plan.version else { return nil }
        if let policy {
            guard let proof = plan.package.proof, Updates.authenticatedPackage(proof, key: policy.key) == plan.package
            else { return nil }
        }
        do { try Data(plan.version.utf8).write(to: file, options: .atomic) } catch { return nil }
        return policy == nil ? nil : plan.package.releaseNotes
    }

    struct PreparedHelper: @unchecked Sendable {
        fileprivate let process: Process
        fileprivate let input: FileHandle

        func commit() throws {
            defer { try? input.close() }
            try input.write(contentsOf: Data([1]))
        }

        func cancel() {
            try? input.close()
            if process.isRunning { process.terminate() }
        }

        func waitUntilExit() -> Int32 {
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    static func startHelper(_ plan: Transaction, executable: URL, pid: pid_t) throws -> PreparedHelper {
        let process = Process()
        let input = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw Failure.process }
        let output = Pipe()
        let ready = DispatchSemaphore(value: 0)
        let reader = output.fileHandleForReading
        let response = ReadyResponse()
        reader.readabilityHandler = { handle in
            response.record(handle.availableData)
            ready.signal()
        }
        defer { reader.readabilityHandler = nil }
        process.executableURL = executable
        process.arguments = ["--update-apply", plan.ticket.path, String(pid)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let helper = PreparedHelper(process: process, input: input.fileHandleForWriting)
        guard ready.wait(timeout: .now() + 20) == .success, response.isReady, process.isRunning else {
            helper.cancel()
            throw Failure.process
        }
        return helper
    }

    private final class ReadyResponse: @unchecked Sendable {
        private let lock = NSLock()
        private var ready = false
        func record(_ data: Data) { lock.withLock { ready = ready || data == Data([1]) } }
        var isReady: Bool { lock.withLock { ready } }
    }

    static func releasePolicy(in bundle: Bundle = .main) -> SigningPolicy? {
        guard let team = bundle.object(forInfoDictionaryKey: "WDBMUpdateSigningTeam") as? String,
              let key = bundle.object(forInfoDictionaryKey: "WDBMUpdatePublicKey") as? String else { return nil }
        return .release(team: team, key: key)
    }

    static func runHelper(ticket: URL, oldPID: pid_t) -> Bool {
        guard oldPID > 1, oldPID == getppid(),
              let data = try? Data(contentsOf: ticket), let plan = try? JSONDecoder().decode(Transaction.self, from: data),
              plan.ticket.resolvingSymlinksInPath().path == ticket.resolvingSymlinksInPath().path, isTransactionLocation(plan),
              Bundle.main.bundleURL.resolvingSymlinksInPath().path == plan.installed.path,
              let policy = releasePolicy() else { return false }
        var parentExited = false
        do {
            try apply(plan, policy: policy, beforeSwap: {
                parentExited = awaitCommitAndExit(oldPID)
                return parentExited
            }, launch: { launch($0, receipt: $1) })
            return true
        } catch {
            if parentExited && version(of: plan.installed) != plan.version {
                try? FileManager.default.removeItem(at: plan.directory)
                _ = run("/usr/bin/open", ["-n", plan.installed.path, "--args", "--update-failed"])
            }
            return false
        }
    }

    static func awaitCommitAndExit(_ oldPID: pid_t) -> Bool {
        do {
            try FileHandle.standardOutput.write(contentsOf: Data([1]))
            guard try FileHandle.standardInput.read(upToCount: 1) == Data([1]) else { return false }
        } catch { return false }
        return waitForExit(oldPID)
    }

    static func waitForExit(_ pid: pid_t, timeout: TimeInterval = 10) -> Bool {
        guard pid > 1 else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while kill(pid, 0) == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        return kill(pid, 0) != 0 && errno == ESRCH
    }

    static func version(of bundle: URL, identifier: String = UpdateInstaller.identifier) -> String? {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }

    private static func validate(_ bundle: URL, version expected: String, policy: SigningPolicy) throws {
        guard version(of: bundle, identifier: policy.identifier) == expected else { throw Failure.metadata }
        var args = ["--verify", "--strict", "--deep"]
        if case let .release(team, _) = policy {
            guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else { throw Failure.signature }
            args += ["-R", "=identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""]
        }
        guard run("/usr/bin/codesign", args + [bundle.path]) else { throw Failure.signature }
    }

    private static func isNewer(_ candidate: String, than current: String) -> Bool {
        func versionParts(_ raw: String) -> [Int]? {
            let values = raw.split(separator: ".").compactMap { Int($0) }
            return values.count == 3 && values.allSatisfy { $0 >= 0 }
                && values.map(String.init).joined(separator: ".") == raw ? values : nil
        }
        guard let candidate = versionParts(candidate), let current = versionParts(current) else { return false }
        return current.lexicographicallyPrecedes(candidate)
    }

    private static func isTransactionLocation(_ plan: Transaction) -> Bool {
        plan.installed.pathExtension == "app"
            && plan.directory.lastPathComponent.hasPrefix(prefix)
            && plan.directory.deletingLastPathComponent().path == plan.installed.deletingLastPathComponent().path
            && plan.directory.resolvingSymlinksInPath().path == plan.directory.path
            && plan.candidate.resolvingSymlinksInPath().path == plan.candidate.path
            && plan.installed.resolvingSymlinksInPath().path == plan.installed.path
    }

    private static func acquireLock(near bundle: URL) throws -> Int32 {
        let hash = SHA256.hash(data: Data(bundle.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let file = bundle.deletingLastPathComponent().appendingPathComponent(".wdbm-install-\(hash).lock")
        let descriptor = file.path.withCString { open($0, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600) }
        guard descriptor >= 0 else { throw Failure.location }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw Failure.location
        }
        return descriptor
    }

    private static func swap(_ left: URL, _ right: URL) throws {
        let result = left.path.withCString { lhs in
            right.path.withCString { rhs in renameatx_np(AT_FDCWD, lhs, AT_FDCWD, rhs, UInt32(RENAME_SWAP)) }
        }
        if result != 0 { throw Failure.location }
    }

    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            if let timeout {
                let deadline = Date().addingTimeInterval(timeout)
                while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
                if process.isRunning { process.terminate(); return false }
            }
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
