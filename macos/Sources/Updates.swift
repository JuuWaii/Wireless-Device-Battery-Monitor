import CryptoKit
import Foundation

enum UpdateStatus: Equatable {
    case idle, checking, noMacRelease, noKey, invalid, current, available(String), manualAvailable(String), failed, preparing
    case downloadFailed, ready(String), automaticPaused, installFailed, cancelled

    func text(language: Language) -> String {
        let key: String
        switch self {
        case .idle: key = "idle"
        case .checking: key = "checking"
        case .noMacRelease: key = "no_release"
        case .noKey: key = "no_key"
        case .invalid: key = "invalid"
        case .current: key = "current"
        case .failed: key = "failed"
        case .preparing: key = "preparing"
        case .installFailed: key = "install_failed"
        case .automaticPaused: key = "automatic_paused"
        case .downloadFailed: return Labels.text("update.download_failed", language)
        case .cancelled: return Labels.text("update.cancelled", language)
        case let .available(version):
            return Labels.text("mac.update.available", language).replacingOccurrences(of: "{version}", with: version)
        case let .manualAvailable(version):
            return Labels.text("mac.update.manual_available", language).replacingOccurrences(of: "{version}", with: version)
        case let .ready(version):
            return Labels.text("mac.update.ready", language).replacingOccurrences(of: "{version}", with: version)
        }
        return Labels.text("mac.update.\(key)", language)
    }
}

struct AutomaticUpdateRetry {
    static let period: TimeInterval = 6 * 60 * 60
    private var failures = 0

    mutating func next(failed: Bool) -> TimeInterval {
        guard failed else {
            failures = 0
            return Self.period
        }
        let delay = min(300 << failures, 3600)
        failures = min(failures + 1, 4)
        return TimeInterval(delay)
    }
}

struct UpdatePackage: Codable, Equatable, Sendable {
    struct Proof: Codable, Equatable, Sendable {
        let manifest: String
        let signature: String
    }

    let version: String
    let size: UInt64
    let sha256: String
    let target: String
    var notes: String?
    var notesEn: String?
    var proof: Proof? = nil

    enum CodingKeys: String, CodingKey { case version, size, sha256, target, notes, notesEn = "notes_en", proof }

    var releaseNotes: ReleaseNotes? {
        let chinese = String((notes ?? "").prefix(16_000))
        let english = String((notesEn ?? "").prefix(16_000))
        return chinese.isEmpty && english.isEmpty ? nil
            : ReleaseNotes(version: version, chinese: chinese, english: english)
    }
}

struct ReleaseNotes: Codable, Sendable {
    let version: String
    let chinese: String
    let english: String

    func text(language: Language) -> String {
        let chinesePreferred = language == .zh || (language == .auto && Locale.preferredLanguages.first?.hasPrefix("zh") == true)
        let primary = chinesePreferred ? chinese : english
        let fallback = chinesePreferred ? english : chinese
        return primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : primary
    }
}

enum Updates {
    static let project = URL(string: "https://github.com/JuuWaii/Wireless-Device-Battery-Monitor")!
    static let releases = project.appendingPathComponent("releases")
    private static let releaseIndex = URL(string: "https://api.github.com/repos/JuuWaii/Wireless-Device-Battery-Monitor/releases?per_page=100")!

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String }
        let body: String?
        let assets: [Asset]
        let tagName: String
        let draft: Bool?
        let prerelease: Bool?

        enum CodingKeys: String, CodingKey { case body, assets, draft, prerelease, tagName = "tag_name" }

        var version: String? {
            guard draft != true, prerelease != true, tagName.hasPrefix("macos-v") else { return nil }
            let version = String(tagName.dropFirst("macos-v".count))
            return Updates.stableVersion(version) == nil ? nil : version
        }
    }

    typealias Offer = (status: UpdateStatus, package: UpdatePackage?, currentNotes: ReleaseNotes?)

    static func lookup(mirrors: [String] = UpdateTransport.defaultMirrors) async -> Offer {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let key = Bundle.main.object(forInfoDictionaryKey: "WDBMUpdatePublicKey") as? String
        var diagnostic = UpdateStatus.failed
        for route in UpdateTransport.routes(for: releaseIndex, mirrors: key == nil ? [] : mirrors) {
            if Task.isCancelled { return (.cancelled, nil, nil) }
            let primary = route == releaseIndex
            let data: Data
            do {
                data = try await UpdateTransport.metadata(from: route, requireFinalURL: primary)
            } catch UpdateTransport.Failure.notFound where primary {
                return (.noMacRelease, nil, nil)
            } catch { continue }
            let offer = channelOffer(data, version: version, key: key, allowManual: primary)
            if primary {
                diagnostic = offer.status
                if offer.status != .invalid && offer.status != .failed { return offer }
            } else {
                // A third-party route only supplies authenticated release data.
                switch offer.status {
                case .available, .current: return offer
                default: break
                }
            }
        }
        if Task.isCancelled { return (.cancelled, nil, nil) }
        return (diagnostic, nil, nil)
    }

    static func packageURL(_ package: UpdatePackage) -> URL {
        releases.appendingPathComponent("download").appendingPathComponent("macos-v\(package.version)")
            .appendingPathComponent("WirelessDeviceBatteryMonitor-macOS-v\(package.version).zip")
    }

    static func releasePage(for status: UpdateStatus) -> URL {
        if case .manualAvailable(let version) = status, stableVersion(version) != nil {
            return releases.appendingPathComponent("tag").appendingPathComponent("macos-v\(version)")
        }
        return releases
    }

    static func channelOffer(_ data: Data, version: String, key: String?, allowManual: Bool = true) -> Offer {
        guard data.count <= 1_048_576, let releases = try? JSONDecoder().decode([Release].self, from: data)
        else { return (.failed, nil, nil) }
        let stable = releases.compactMap { release -> (Release, [UInt64])? in
            guard let tag = release.version, let parts = stableVersion(tag) else { return nil }
            return (release, parts)
        }.sorted { $1.1.lexicographicallyPrecedes($0.1) }
        for (release, _) in stable {
            let offer = signedOffer(release, version: version, key: key, allowManual: allowManual)
            if offer.status != .noMacRelease { return offer }
        }
        return (.noMacRelease, nil, nil)
    }

    static func evaluate(_ data: Data, version: String, key: String?) -> UpdateStatus {
        signedOffer(data, version: version, key: key).status
    }

    static func signedOffer(_ data: Data, version: String, key: String?, allowManual: Bool = true) -> Offer {
        guard data.count <= 1_048_576, let release = try? JSONDecoder().decode(Release.self, from: data) else {
            return (.failed, nil, nil)
        }
        return signedOffer(release, version: version, key: key, allowManual: allowManual)
    }

    private static func signedOffer(_ release: Release, version: String, key: String?, allowManual: Bool) -> Offer {
        guard let tagVersion = release.version, let next = stableVersion(tagVersion), let current = stableVersion(version)
        else { return (.noMacRelease, nil, nil) }
        let names = Set(release.assets.map(\.name))
        let manual = allowManual && names.contains("Wireless-Device-Battery-Monitor-macOS-\(tagVersion)-universal.dmg")
            && names.contains("SHA256SUMS")
        let signedZip = names.contains("WirelessDeviceBatteryMonitor-macOS-v\(tagVersion).zip")
        if !signedZip || key == nil {
            if manual {
                return (current.lexicographicallyPrecedes(next) ? .manualAvailable(tagVersion) : .current, nil, nil)
            }
            return (signedZip ? .noKey : .noMacRelease, nil, nil)
        }
        guard let key, hex(key)?.count == 32 else { return (.noKey, nil, nil) }
        let body = release.body?.replacingOccurrences(of: "\r\n", with: "\n") ?? ""
        guard let start = body.range(of: "<!-- gpui-update-manifest\n"),
              let end = body[start.upperBound...].range(of: "\n-->"),
              let envelopeData = body[start.upperBound..<end.lowerBound].data(using: .utf8), envelopeData.count <= 65_536,
              let proof = try? JSONDecoder().decode(UpdatePackage.Proof.self, from: envelopeData),
              let manifest = authenticatedPackage(proof, key: key),
              manifest.version == tagVersion else {
            return (.invalid, nil, nil)
        }
        if current.lexicographicallyPrecedes(next) { return (.available(manifest.version), manifest, nil) }
        return (.current, nil, current == next ? manifest.releaseNotes : nil)
    }

    static func authenticatedPackage(_ proof: UpdatePackage.Proof, key: String) -> UpdatePackage? {
        guard let keyData = hex(key), keyData.count == 32,
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signature = hex(proof.signature), signature.count == 64,
              let manifest = proof.manifest.data(using: .utf8), manifest.count <= 65_536,
              publicKey.isValidSignature(signature, for: manifest),
              var package = try? JSONDecoder().decode(UpdatePackage.self, from: manifest),
              package.proof == nil, stableVersion(package.version) != nil, package.target == "universal-apple-darwin",
              (1...100_663_296).contains(package.size), hex(package.sha256)?.count == 32 else { return nil }
        package.proof = proof
        return package
    }

    private static func stableVersion(_ version: String) -> [UInt64]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { UInt64($0) }
        guard values.count == 3, values.map(String.init).joined(separator: ".") == version else { return nil }
        return values
    }

    private static func hex(_ value: String) -> Data? {
        let input = Array(value.utf8)
        guard input.count.isMultiple(of: 2) else { return nil }
        var result = Data()
        for i in stride(from: 0, to: input.count, by: 2) {
            guard let high = nibble(input[i]), let low = nibble(input[i + 1]) else { return nil }
            result.append(high * 16 + low)
        }
        return result
    }

    private static func nibble(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: value - 48
        case 65...70: value - 55
        case 97...102: value - 87
        default: nil
        }
    }
}
