import AppKit
import SwiftUI

/// Colors for the parts of a published name, shared by the Services tab and
/// the Service TLS section: service, namespace, cluster (or fleet), domain.
/// Bright on dark, darker on light, so each part keeps its contrast.
enum NamePartColor {
    static let service = adaptive(dark: (0.49, 0.77, 1.00), light: (0.05, 0.40, 0.75))
    static let namespace = adaptive(dark: (1.00, 0.72, 0.42), light: (0.70, 0.38, 0.00))
    static let cluster = adaptive(dark: (0.84, 0.65, 1.00), light: (0.50, 0.25, 0.75))
    static let domain = Color.secondary
    static let separator = Color.secondary.opacity(0.7)

    private static func adaptive(dark: (Double, Double, Double), light: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let d = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (r, g, b) = d ? dark : light
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
    }
}

/// A published name with its parts colored: `<svc>.<ns>` (automatic),
/// `<svc>-<ns>` (alias), anything else as one service-colored part, then
/// `.<cluster>.<domain>`. An optional scheme and port wrap it as a URL.
struct ColoredName: View {
    let name: String
    let service: String
    let namespace: String
    /// The zone the name is under: `<cluster>.<domain>` or `<fleet>.<domain>`.
    let zone: String
    let domain: String
    var scheme: String? = nil
    var port: Int? = nil
    var weight: Font.Weight = .regular

    var body: some View {
        text.font(.system(.callout, design: .monospaced).weight(weight))
    }

    private var text: Text {
        var parts: [Text] = []
        if let scheme { parts.append(Text(verbatim: "\(scheme)://").foregroundColor(NamePartColor.domain)) }
        if name.hasSuffix("." + zone) {
            let prefix = String(name.dropLast(zone.count + 1))
            let owner = zone.hasSuffix("." + domain) ? String(zone.dropLast(domain.count + 1)) : zone
            if let sep = [".", "-"].first(where: { prefix == "\(service)\($0)\(namespace)" }) {
                parts += [Text(verbatim: service).foregroundColor(NamePartColor.service),
                          Text(verbatim: sep).foregroundColor(NamePartColor.separator),
                          Text(verbatim: namespace).foregroundColor(NamePartColor.namespace)]
            } else {
                parts.append(Text(verbatim: prefix).foregroundColor(NamePartColor.service))
            }
            parts += [Text(verbatim: ".").foregroundColor(NamePartColor.separator),
                      Text(verbatim: owner).foregroundColor(NamePartColor.cluster),
                      Text(verbatim: ".\(domain)").foregroundColor(NamePartColor.domain)]
        } else {
            parts.append(Text(verbatim: name).foregroundColor(NamePartColor.service))
        }
        if let port { parts.append(Text(verbatim: ":\(port)").foregroundColor(NamePartColor.domain)) }
        return joined(parts)
    }
}

/// Concatenates styled Text runs (Text + Text is deprecated on macOS 26).
func joined(_ parts: [Text]) -> Text {
    parts.reduce(Text(verbatim: "")) { Text("\($0)\($1)") }
}

/// A zone, colored like names: `*.` (or nothing), the cluster or fleet part,
/// then the domain. `*.bco1.demo.internal`.
struct ZoneName: View {
    let zone: String
    let domain: String
    var wildcard = true
    var font: Font = .system(.callout, design: .monospaced)

    var body: some View {
        let owner = zone.hasSuffix("." + domain) ? String(zone.dropLast(domain.count + 1)) : zone
        return joined([
            Text(verbatim: wildcard ? "*." : "").foregroundColor(NamePartColor.domain),
            Text(verbatim: owner).foregroundColor(NamePartColor.cluster),
            Text(verbatim: owner == zone ? "" : ".\(domain)").foregroundColor(NamePartColor.domain),
        ])
        .font(font)
    }
}

/// The key to the colors: service.namespace.cluster.domain.
struct NamePartsLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("Name parts").font(.caption).foregroundStyle(.secondary)
            joined([Text("service").foregroundColor(NamePartColor.service),
                    Text(".").foregroundColor(NamePartColor.separator),
                    Text("namespace").foregroundColor(NamePartColor.namespace),
                    Text(".").foregroundColor(NamePartColor.separator),
                    Text("cluster").foregroundColor(NamePartColor.cluster),
                    Text(".").foregroundColor(NamePartColor.separator),
                    Text("domain").foregroundColor(NamePartColor.domain)])
                .font(.caption.monospaced())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        .help("Automatic names are <service>.<namespace>.<cluster>.<domain>; aliases join the first two with a dash (<service>-<namespace>), so the cluster's wildcard certificate covers them.")
    }
}

/// A borderless copy icon that turns into a checkmark for two seconds.
struct CopyIconButton: View {
    let text: String
    let help: String
    var systemImage = "doc.on.doc"
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : systemImage)
                .imageScale(.small)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

/// A titled YAML snippet with a copy button.
struct RecipeView: View {
    let title: String
    let note: String
    let yaml: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: title).font(.caption.weight(.semibold))
                Spacer()
                CopyIconButton(text: yaml, help: "Copy the YAML")
            }
            Text(verbatim: note)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: yaml)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.2)))
        }
    }
}

/// The URL scheme a Service port speaks, when something on the port says so.
/// Order of trust: `appProtocol` (explicit, so a non-HTTP value means no
/// link), then the port name's protocol prefix (`http`, `https-admin` — the
/// Istio convention), then the well-known port numbers.
struct PortScheme: Equatable {
    let name: String
    let reason: String

    static func infer(_ port: KubeService.Port) -> PortScheme? {
        guard port.protocolValue.uppercased() == "TCP" else { return nil }
        if let app = port.appProtocol?.lowercased() {
            switch app {
            case "http", "http2", "h2c", "kubernetes.io/h2c":
                return PortScheme(name: "http", reason: "from appProtocol \(app)")
            case "https":
                return PortScheme(name: "https", reason: "from appProtocol \(app)")
            default:
                return nil
            }
        }
        if let name = port.name?.lowercased() {
            let prefix = name.split(separator: "-").first.map(String.init) ?? name
            switch prefix {
            case "http", "http2", "h2c":
                return PortScheme(name: "http", reason: "from the port name \(name)")
            case "https":
                return PortScheme(name: "https", reason: "from the port name \(name)")
            default:
                break
            }
        }
        switch port.port {
        case 80, 8080:
            return PortScheme(name: "http", reason: "guessed from port \(port.port)")
        case 443, 8443:
            return PortScheme(name: "https", reason: "guessed from port \(port.port)")
        default:
            return nil
        }
    }
}
