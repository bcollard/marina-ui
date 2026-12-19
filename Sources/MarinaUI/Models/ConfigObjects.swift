import Foundation

/// A ConfigMap or Secret, flattened for the Config tab. Secret values are
/// base64-decoded here once, so the view only ever deals with text or bytes.
struct ConfigObject: Identifiable, Sendable, Hashable {
    enum Kind: String, Sendable, Hashable, CaseIterable {
        case configMap = "ConfigMap"
        case secret = "Secret"
    }

    let kind: Kind
    let name: String
    let namespace: String
    /// Secret `type` (Opaque, kubernetes.io/tls, helm.sh/release.v1…); nil for ConfigMaps.
    let type: String?
    let created: Date?
    let immutable: Bool
    let entries: [ConfigEntry]

    var id: String { "\(kind.rawValue)/\(namespace)/\(name)" }
}

struct ConfigEntry: Identifiable, Sendable, Hashable {
    enum Value: Sendable, Hashable {
        case text(String)
        /// Not valid UTF-8 (or contains NUL): kept as base64 for display.
        case binary(base64: String, bytes: Int)
    }

    let key: String
    let value: Value

    var id: String { key }

    var byteCount: Int {
        switch value {
        case .text(let s): return s.utf8.count
        case .binary(_, let n): return n
        }
    }

    /// What a Copy button puts on the pasteboard.
    var copyText: String {
        switch value {
        case .text(let s): return s
        case .binary(let b64, _): return b64
        }
    }
}

/// `kubectl get configmaps,secrets -A -o json` item. Both kinds come back in
/// one list; `kind` tells them apart.
struct RawConfigObject: Decodable, Sendable {
    let kind: String?
    let metadata: Meta
    let type: String?
    let immutable: Bool?
    let data: [String: String]?
    let binaryData: [String: String]?

    struct Meta: Decodable, Sendable {
        let name: String
        let namespace: String?
        let creationTimestamp: String?
    }

    var flattened: ConfigObject? {
        let kind: ConfigObject.Kind
        switch self.kind {
        case "ConfigMap": kind = .configMap
        case "Secret": kind = .secret
        default: return nil
        }
        var entries: [ConfigEntry] = []
        for (k, v) in data ?? [:] {
            // ConfigMap `data` is plain text; Secret `data` is base64.
            entries.append(ConfigEntry(key: k, value: kind == .secret ? Self.decode(v) : .text(v)))
        }
        for (k, v) in binaryData ?? [:] {
            entries.append(ConfigEntry(key: k, value: Self.decode(v)))
        }
        entries.sort { $0.key < $1.key }
        return ConfigObject(
            kind: kind,
            name: metadata.name,
            namespace: metadata.namespace ?? "default",
            type: kind == .secret ? type : nil,
            created: metadata.creationTimestamp.flatMap { ISO8601DateFormatter().date(from: $0) },
            immutable: immutable ?? false,
            entries: entries
        )
    }

    static func decode(_ b64: String) -> ConfigEntry.Value {
        guard let data = Data(base64Encoded: b64) else { return .binary(base64: b64, bytes: b64.utf8.count) }
        if !data.contains(0), let s = String(data: data, encoding: .utf8) {
            return .text(s)
        }
        return .binary(base64: b64, bytes: data.count)
    }
}
