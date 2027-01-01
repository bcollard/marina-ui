import SwiftUI

/// LoadBalancer Services, one section per namespace, one row per Service:
/// what it is (name, ports), where to reach it (names, then IP:port, each with
/// its copy button), and whether a marina certificate covers one of its names.
struct ServicesTabView: View {
    @Bindable var model: AppModel
    let cluster: KindCluster
    let services: [KubeService]
    let bridgeCIDR: String?
    /// Switches to the Overview tab (cluster certificate, cert-manager).
    var openOverview: () -> Void = {}
    @State private var showRecipes = false

    private var loadBalancers: [KubeService] { services.filter(\.isLoadBalancer) }

    private var namespaces: [(name: String, services: [KubeService])] {
        Dictionary(grouping: loadBalancers) { $0.metadata.namespace ?? "default" }
            .map { ($0.key, $0.value.sorted { $0.metadata.name < $1.metadata.name }) }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        if loadBalancers.isEmpty {
            ContentUnavailableView {
                Label("No LoadBalancer services", systemImage: "network")
            } description: {
                Text("Expose a workload with `type: LoadBalancer` and MetalLB will assign it an IP from the kind bridge CIDR.")
            }
            .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                header
                if model.dnsZone(for: cluster.name) != nil,
                   let state = model.systemResolver, state != .ok,
                   let domain = model.localDNS?.domain {
                    SystemResolverBanner(state: state, domain: domain)
                }
                ForEach(namespaces, id: \.name) { ns in
                    namespaceSection(ns.name, ns.services)
                }
                if model.localCA?.enabled == true, let zone = model.dnsZone(for: cluster.name) {
                    DisclosureGroup(isExpanded: $showRecipes) {
                        recipes(zone: zone).padding(.top, 6)
                    } label: {
                        Text("Serve a Service over HTTPS").font(.callout)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("LoadBalancer Services").font(.headline)
            Text("\(loadBalancers.count) in \(namespaces.count) namespace\(namespaces.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if model.dnsZone(for: cluster.name) != nil {
                NamePartsLegend()
            } else if let cidr = bridgeCIDR {
                Text("kind bridge \(cidr)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func namespaceSection(_ ns: String, _ svcs: [KubeService]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: ns)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(NamePartColor.namespace)
                Text("· \(svcs.count)").font(.caption).foregroundStyle(.secondary)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    columnHeader("Service")
                    columnHeader("Reach it at")
                    columnHeader("TLS")
                }
                ForEach(svcs) { svc in
                    Divider().gridCellColumns(3)
                    ServiceRow(model: model, cluster: cluster, service: svc, openOverview: openOverview)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.15)))
        }
    }

    private func columnHeader(_ title: String) -> some View {
        Text(title).font(.caption).foregroundStyle(.tertiary)
    }

    /// Copy-ready YAML, for the first Service no certificate covers.
    private func recipes(zone: String) -> some View {
        let svc = loadBalancers.first { s in
            !model.dnsNames(for: s, in: cluster.name).contains { model.wildcardCoverage(for: $0.name, in: cluster.name) != nil }
        } ?? loadBalancers[0]
        let ns = svc.metadata.namespace ?? "default"
        let host = model.aliasName(for: svc, in: cluster.name) ?? "\(svc.metadata.name)-\(ns).\(zone)"
        let port = (svc.spec.ports ?? []).first { $0.protocolValue.uppercased() == "TCP" }?.port ?? 80
        let auto = model.automaticName(for: svc, in: cluster.name) ?? "\(svc.metadata.name).\(ns).\(zone)"
        let certManager: String = {
            switch model.clusterDetail?.certManager {
            case .ready: return "cert-manager and the marina-ca ClusterIssuer are installed."
            case .noIssuer: return "cert-manager is installed; create the marina-ca ClusterIssuer from the Overview tab."
            default: return "Needs cert-manager: install it from the Overview tab (one click)."
            }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            Text("marina issues the certificate; the pod, or an ingress controller, serves TLS with it. Examples for \(ns)/\(svc.metadata.name):")
                .font(.caption)
                .foregroundStyle(.secondary)
            RecipeView(
                title: "Ingress with the cluster wildcard (\(host))",
                note: "Needs an ingress controller, and the Secret marina-wildcard-tls in \(ns) (Copy to namespace, in the Overview tab). The host resolves once it has a DNS name: on the controller's Service (annotation), or with network.dns.ingress: true.",
                yaml: """
                apiVersion: networking.k8s.io/v1
                kind: Ingress
                metadata:
                  name: \(svc.metadata.name)
                  namespace: \(ns)
                spec:
                  tls:
                    - hosts: [\(host)]
                      secretName: marina-wildcard-tls
                  rules:
                    - host: \(host)
                      http:
                        paths:
                          - path: /
                            pathType: Prefix
                            backend:
                              service:
                                name: \(svc.metadata.name)
                                port:
                                  number: \(port)
                """)
            RecipeView(
                title: "cert-manager Certificate for the automatic name (\(auto))",
                note: "\(certManager) The pod mounts Secret \(svc.metadata.name)-tls.",
                yaml: """
                apiVersion: cert-manager.io/v1
                kind: Certificate
                metadata:
                  name: \(svc.metadata.name)-tls
                  namespace: \(ns)
                spec:
                  secretName: \(svc.metadata.name)-tls
                  dnsNames: [\(auto)]
                  issuerRef:
                    kind: ClusterIssuer
                    name: marina-ca
                """)
        }
    }
}

/// One Service as a grid row.
private struct ServiceRow: View {
    @Bindable var model: AppModel
    let cluster: KindCluster
    let service: KubeService
    let openOverview: () -> Void

    private var ns: String { service.metadata.namespace ?? "default" }
    private var ips: [String] { service.externalIPs }
    private var ports: [KubeService.Port] { service.spec.ports ?? [] }
    private var names: [LocalDNSRecord] { model.dnsNames(for: service, in: cluster.name) }
    /// Names added from this row that ExternalDNS hasn't published yet.
    private var pendingNames: [String] {
        let published = Set(names.map(\.name))
        let suggested = model.suggestedTLSName(for: service, in: cluster.name)
        return model.pendingHostnames
            .filter { !published.contains($0) && ($0 == suggested || service.hostnameAnnotation.contains($0)) }
            .sorted()
    }
    private var caEnabled: Bool { model.localCA?.enabled == true && model.dnsZone(for: cluster.name) != nil }
    /// The port a name links to: the first one that says it speaks HTTP(S).
    private var webPort: (port: KubeService.Port, scheme: PortScheme)? {
        ports.lazy.compactMap { p in PortScheme.infer(p).map { (p, $0) } }.first
    }

    var body: some View {
        GridRow {
            serviceCell
            reachCell
                .gridColumnAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            tlsCell
        }
    }

    private var serviceCell: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: service.metadata.name).font(.headline)
            Text(verbatim: portsSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(portsHelp)
        }
        .frame(minWidth: 130, alignment: .leading)
    }

    private var portsSummary: String {
        ports.map { p in
            var s = "\(p.port)/\(p.protocolValue.uppercased())"
            if let scheme = PortScheme.infer(p) { s += " \(scheme.name)" }
            return s
        }.joined(separator: " · ")
    }

    private var portsHelp: String {
        ports.map { p in
            var parts = ["\(p.port)/\(p.protocolValue.uppercased())"]
            if let n = p.name { parts.append("name \(n)") }
            if let a = p.appProtocol { parts.append("appProtocol \(a)") }
            if let t = p.targetPortString, t != String(p.port) { parts.append("→ container port \(t)") }
            return parts.joined(separator: ", ")
        }.joined(separator: "\n")
    }

    @ViewBuilder
    private var reachCell: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ips.isEmpty {
                Text("Waiting for MetalLB to assign an IP…").font(.caption).foregroundStyle(.orange)
            } else {
                ForEach(pendingNames, id: \.self) { name in
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(verbatim: name)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text("publishing, about 15 s").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                ForEach(names) { rec in nameLine(rec) }
                if names.isEmpty, let message = emptyNamesText {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(ips, id: \.self) { ip in ipLine(ip) }
            }
        }
    }

    private func nameLine(_ rec: LocalDNSRecord) -> some View {
        let zone = model.isFleetName(rec.name, in: cluster.name)
            ? model.fleetZone(for: cluster.name) ?? ""
            : model.dnsZone(for: cluster.name) ?? ""
        let web = webPort
        let defaultPort = web.map { ($0.scheme.name == "http" && $0.port.port == 80) || ($0.scheme.name == "https" && $0.port.port == 443) } ?? true
        let url = web.flatMap { URL(string: "\($0.scheme.name)://\(rec.name)\(defaultPort ? "" : ":\($0.port.port)")") }
        let source = model.dnsNameSource(rec.name, for: service, in: cluster.name)
        let covered = model.wildcardCoverage(for: rec.name, in: cluster.name) != nil
        let colored = ColoredName(name: rec.name, service: service.metadata.name, namespace: ns,
                                  zone: zone, domain: model.localDNS?.domain ?? "",
                                  scheme: web?.scheme.name, port: defaultPort ? nil : web?.port.port)
        return HStack(spacing: 6) {
            resolutionDot(rec)
            if let url {
                Link(destination: url) { colored }
                    .help("Open \(url.absoluteString)")
            } else {
                colored.textSelection(.enabled)
            }
            CopyIconButton(text: url?.absoluteString ?? rec.name, help: "Copy \(url?.absoluteString ?? rec.name)")
            Text(sourceText(source, covered: covered))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help(sourceHelp(source))
            if web?.scheme.name == "https", caEnabled, !covered {
                Text("browser will warn")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("No marina certificate covers \(rec.name), unless the workload serves one of its own.")
            }
        }
        .contextMenu {
            Button("Copy name") { copy(rec.name) }
            Button("Copy dig command") {
                copy(model.localDNS?.server.map { "dig @\($0) \(rec.name) +short" } ?? "dscacheutil -q host -a name \(rec.name)")
            }
        }
    }

    private func ipLine(_ ip: String) -> some View {
        HStack(spacing: 6) {
            probeDot(ip)
            ForEach(ports) { p in
                HStack(spacing: 2) {
                    Text(verbatim: "\(ip):\(p.port)")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    CopyIconButton(text: "\(ip):\(p.port)", help: "Copy \(ip):\(p.port)")
                }
            }
            if model.isRoutable(ip) == false {
                Text("outside the kind network: no route from the Mac")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var tlsCell: some View {
        if !caEnabled {
            Text("—").foregroundStyle(.tertiary)
        } else if let rec = names.first(where: { model.wildcardCoverage(for: $0.name, in: cluster.name) != nil }) {
            let alias = model.dnsNameSource(rec.name, for: service, in: cluster.name) == .alias
            Label(alias ? "Alias covered" : "Covered", systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .help("\(rec.name) is covered by the cluster's wildcard certificate, trusted by this Mac.")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label("Not covered", systemImage: "lock.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
                if model.localCA?.cluster(cluster.name) == nil {
                    Button("Issue the wildcard", action: openOverview)
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("This cluster has no wildcard certificate yet: issue it from the Overview tab.")
                } else if let pending = pendingNames.first {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Publishing…").font(.caption).foregroundStyle(.secondary)
                    }
                    .help("\(pending) is in the Service's annotation; ExternalDNS publishes it within ~15 s.")
                } else if let name = model.suggestedTLSName(for: service, in: cluster.name), !ips.isEmpty {
                    let zone = model.dnsZone(for: cluster.name) ?? ""
                    Button("Add \(name.hasSuffix("." + zone) ? String(name.dropLast(zone.count + 1)) : name)") {
                        Task { await model.addHostname(name, to: service, in: cluster) }
                    }
                    .controlSize(.small)
                    .disabled(model.inFlightAction != nil || model.clusterDetail?.externalDNS == .missing)
                    .help("Adds \(name) to the Service's external-dns.kubernetes.io/hostname annotation. ExternalDNS publishes it within ~15 s; the cluster wildcard covers it.")
                }
            }
        }
    }

    private var emptyNamesText: String? {
        guard model.dnsZone(for: cluster.name) != nil else { return nil }
        switch model.clusterDetail?.externalDNS {
        case .missing: return "No DNS name: this cluster isn't attached to local DNS (Overview tab)."
        case .notReady: return "No DNS name yet: ExternalDNS isn't ready."
        default: return "No DNS name yet: ExternalDNS publishes new Services within ~15 s."
        }
    }

    private func sourceText(_ s: DNSNameSource, covered: Bool) -> String {
        switch s {
        case .annotation: return "your name"
        case .alias: return covered ? "alias, covered by the wildcard" : "alias"
        case .automatic: return "automatic"
        case .sharedVIP: return "same IP"
        }
    }

    private func sourceHelp(_ s: DNSNameSource) -> String {
        switch s {
        case .annotation: return "From the Service's external-dns.kubernetes.io/hostname annotation."
        case .alias: return "network.dns.aliasTemplate: one label under the cluster zone, so the cluster's wildcard certificate covers it."
        case .automatic: return "network.dns.nameTemplate: <service>.<namespace>.<cluster>.<domain>. Two labels, which the cluster wildcard does not cover."
        case .sharedVIP: return "Published by another object on the same IP: another Service, or an Ingress host."
        }
    }

    @ViewBuilder
    private func resolutionDot(_ rec: LocalDNSRecord) -> some View {
        if let r = (model.nameResolutions[cluster.name] ?? [:])[rec.name] {
            let (color, text) = verdict(r, rec)
            Circle().fill(color).frame(width: 7, height: 7).help(text)
        } else {
            ProgressView().controlSize(.mini).help("Resolving…")
        }
    }

    private func verdict(_ r: NameResolution, _ rec: LocalDNSRecord) -> (Color, String) {
        if r.addresses.contains(rec.ip) { return (.green, "Resolves on this Mac to \(rec.ip)") }
        if r.addresses.isEmpty, case .bypassed = model.systemResolver {
            return (.red, "Does not resolve on this Mac: macOS sends the zone's lookups past /etc/resolver (see the warning above).")
        }
        if r.addresses.isEmpty {
            return (.red, "Does not resolve on this Mac yet. macOS caches a failed lookup for ~75 s.")
        }
        return (.orange, "Resolves to \(r.addresses.joined(separator: ", ")), not \(rec.ip): a stale cached answer, or another resolver claims the domain")
    }

    @ViewBuilder
    private func probeDot(_ ip: String) -> some View {
        let tcp = ports.first { $0.protocolValue.uppercased() == "TCP" }
        if let tcp, let probe = (model.serviceProbes[cluster.name] ?? [:])["\(ip):\(tcp.port)"] {
            Circle()
                .fill(probe.isOpen ? Color.green : Color.red)
                .frame(width: 7, height: 7)
                .help(probe.isOpen ? "TCP connect to \(ip):\(tcp.port) succeeded" : "TCP connect to \(ip):\(tcp.port) failed")
        } else if tcp == nil {
            Image(systemName: "minus.circle").font(.caption).foregroundStyle(.tertiary)
        } else {
            ProgressView().controlSize(.mini).help("Probing…")
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
