import Foundation

/// Gateway API objects, as the Services tab shows them: Gateways with their
/// listeners, and the HTTPRoutes attached to them.
struct GatewayAPISnapshot: Sendable, Hashable {
    var gateways: [KubeGateway] = []
    var routes: [KubeHTTPRoute] = []
    var classes: [String] = []

    func routes(of gw: KubeGateway) -> [KubeHTTPRoute] {
        routes.filter { r in
            (r.spec.parentRefs ?? []).contains { ref in
                ref.name == gw.metadata.name
                    && (ref.namespace ?? r.metadata.namespace ?? "default") == (gw.metadata.namespace ?? "default")
            }
        }
    }
}

struct KubeGateway: Decodable, Sendable, Hashable, Identifiable {
    var id: String { "\(metadata.namespace ?? "")/\(metadata.name)" }
    let metadata: ObjectMeta
    let spec: Spec
    let status: Status?

    struct Spec: Decodable, Sendable, Hashable {
        let gatewayClassName: String
        let listeners: [Listener]
    }

    struct Listener: Decodable, Sendable, Hashable, Identifiable {
        var id: String { name }
        let name: String
        let hostname: String?
        let port: Int
        let `protocol`: String
        let tls: TLS?

        struct TLS: Decodable, Sendable, Hashable {
            let certificateRefs: [Ref]?
            struct Ref: Decodable, Sendable, Hashable {
                let name: String
                let namespace: String?
            }
        }
    }

    struct Status: Decodable, Sendable, Hashable {
        let addresses: [Address]?
        let conditions: [Condition]?
        let listeners: [ListenerStatus]?

        struct Address: Decodable, Sendable, Hashable { let value: String }
        struct Condition: Decodable, Sendable, Hashable {
            let type: String
            let status: String
            let reason: String?
            let message: String?
        }
        struct ListenerStatus: Decodable, Sendable, Hashable {
            let name: String
            let attachedRoutes: Int?
            let conditions: [Condition]?
        }
    }

    var addresses: [String] { status?.addresses?.map(\.value) ?? [] }

    /// Programmed=True: the implementation has configured it.
    var programmed: Bool? {
        status?.conditions?.first { $0.type == "Programmed" }.map { $0.status == "True" }
    }

    func listenerStatus(_ name: String) -> Status.ListenerStatus? {
        status?.listeners?.first { $0.name == name }
    }
}

struct KubeHTTPRoute: Decodable, Sendable, Hashable, Identifiable {
    var id: String { "\(metadata.namespace ?? "")/\(metadata.name)" }
    let metadata: ObjectMeta
    let spec: Spec

    struct Spec: Decodable, Sendable, Hashable {
        let parentRefs: [ParentRef]?
        let hostnames: [String]?
    }

    struct ParentRef: Decodable, Sendable, Hashable {
        let name: String
        let namespace: String?
        let sectionName: String?
    }
}
