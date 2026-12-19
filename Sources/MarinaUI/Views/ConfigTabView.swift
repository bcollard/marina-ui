import AppKit
import SwiftUI

/// ConfigMaps and Secrets of one cluster, read-only. Each object expands to
/// its keys; Secret values are base64-decoded. A value longer than
/// `inlineLimit` characters, or spanning several lines, shows a one-line
/// preview and an Expand button.
struct ConfigTabView: View {
    let cluster: KindCluster

    @State private var objects: [ConfigObject] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var error: String?
    @State private var kindFilter: KindFilter = .all
    @State private var namespace: String = Self.allNamespaces
    @State private var showSystem = false
    @State private var search = ""
    @State private var expandedObjects: Set<String> = []
    @State private var expandedValues: Set<String> = []
    /// Secret values are masked until asked for: the app is used for demos
    /// and screen shares.
    @State private var revealSecrets = false

    enum KindFilter: String, CaseIterable, Hashable {
        case all = "All", configMap = "ConfigMaps", secret = "Secrets"
    }

    static let inlineLimit = 64
    /// Above this, an expanded value is cut in the view (Copy still gets all of it).
    private static let displayLimit = 200_000
    private static let allNamespaces = "__all__"
    private static let systemNamespaces: Set<String> = [
        "kube-system", "kube-public", "kube-node-lease", "local-path-storage",
        "metallb-system", "external-dns", "cert-manager",
    ]

    private var kube: KubeClient { KubeClient(kubeconfigPath: cluster.kubeconfigPath) }

    /// kube-root-ca.crt is in every namespace; it counts as system noise.
    private func isSystem(_ o: ConfigObject) -> Bool {
        Self.systemNamespaces.contains(o.namespace)
            || (o.kind == .configMap && o.name == "kube-root-ca.crt")
    }

    private var namespaces: [String] {
        Set(objects.filter { showSystem || !isSystem($0) }.map(\.namespace)).sorted()
    }

    private var visible: [ConfigObject] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return objects
            .filter { o in
                switch kindFilter {
                case .all: true
                case .configMap: o.kind == .configMap
                case .secret: o.kind == .secret
                }
            }
            .filter { namespace == Self.allNamespaces ? (showSystem || !isSystem($0)) : $0.namespace == namespace }
            .filter { o in
                q.isEmpty || o.name.lowercased().contains(q)
                    || o.entries.contains { $0.key.lowercased().contains(q) }
            }
            .sorted {
                if $0.namespace != $1.namespace { return $0.namespace < $1.namespace }
                if $0.kind != $1.kind { return $0.kind == .configMap }
                return $0.name < $1.name
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            if !loaded && loading {
                ProgressView("Reading ConfigMaps and Secrets…")
            } else {
                summary
                listCard
            }
        }
        .task(id: cluster.name) {
            await load()
        }
    }

    // MARK: - Toolbar & summary

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $kindFilter) {
                ForEach(KindFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            Picker("Namespace", selection: $namespace) {
                Text("All namespaces").tag(Self.allNamespaces)
                Divider()
                ForEach(namespaces, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .frame(minWidth: 140, maxWidth: 200)
            Toggle("System", isOn: $showSystem)
                .toggleStyle(.checkbox)
                .help("kube-system, metallb-system, external-dns…, and the kube-root-ca.crt ConfigMap in every namespace")
            TextField("Filter names and keys", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, maxWidth: 200)
            Spacer(minLength: 0)
            Toggle(isOn: $revealSecrets) {
                Image(systemName: revealSecrets ? "eye.slash" : "eye")
            }
            .toggleStyle(.button)
            .tint(revealSecrets ? .orange : nil)
            .help(revealSecrets ? "Mask Secret values" : "Reveal decoded Secret values")
            if loading { ProgressView().controlSize(.small) }
            Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                .help("Re-read ConfigMaps and Secrets")
                .disabled(loading)
        }
        .controlSize(.small)
        .onChange(of: showSystem) { _, on in
            if !on, Self.systemNamespaces.contains(namespace) { namespace = Self.allNamespaces }
        }
    }

    private var summary: some View {
        let v = visible
        let cms = v.filter { $0.kind == .configMap }.count
        return HStack(spacing: 8) {
            pill("ConfigMaps", "\(cms)")
            pill("Secrets", "\(v.count - cms)")
            Spacer()
            if !v.isEmpty {
                Button(expandedObjects.isEmpty ? "Expand all" : "Collapse all") {
                    expandedObjects = expandedObjects.isEmpty ? Set(v.map(\.id)) : []
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .font(.callout)
    }

    // MARK: - List

    private var listCard: some View {
        GroupBox {
            let v = visible
            if v.isEmpty {
                Text(search.isEmpty ? "Nothing to show." : "No match for \"\(search)\".")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    listHeader
                    ForEach(v) { o in
                        Divider()
                        objectRow(o)
                        if expandedObjects.contains(o.id) {
                            entriesList(o)
                                .padding(.leading, 22)
                                .padding(.bottom, 8)
                        }
                    }
                }
                .padding(4)
            }
        }
    }

    private var listHeader: some View {
        HStack(spacing: 8) {
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Namespace").frame(width: 140, alignment: .leading)
            Text("Type").frame(width: 150, alignment: .leading)
            Text("Keys").frame(width: 40, alignment: .trailing)
            Text("Age").frame(width: 56, alignment: .trailing)
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .padding(.leading, 22)
        .padding(.bottom, 4)
    }

    private func objectRow(_ o: ConfigObject) -> some View {
        let open = expandedObjects.contains(o.id)
        return Button {
            if open { expandedObjects.remove(o.id) } else { expandedObjects.insert(o.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 14)
                HStack(spacing: 6) {
                    Image(systemName: o.kind == .secret ? "key.fill" : "doc.text")
                        .foregroundStyle(o.kind == .secret ? .orange : .blue)
                        .frame(width: 16)
                    Text(o.name).lineLimit(1).truncationMode(.middle)
                    if o.immutable {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("immutable")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(o.namespace)
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: 140, alignment: .leading)
                Text(o.type ?? "ConfigMap")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: 150, alignment: .leading)
                    .help(o.type ?? "")
                Text("\(o.entries.count)")
                    .font(.callout.monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
                age(o.created).frame(width: 56, alignment: .trailing)
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func entriesList(_ o: ConfigObject) -> some View {
        if o.entries.isEmpty {
            Text("No data.").font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(o.entries) { e in
                    entryRow(o, e)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.06)))
        }
    }

    private func entryRow(_ o: ConfigObject, _ e: ConfigEntry) -> some View {
        let valueID = "\(o.id)#\(e.key)"
        let masked = o.kind == .secret && !revealSecrets
        let display = Self.displayText(e)
        let long = Self.isLong(display)
        let open = expandedValues.contains(valueID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(e.key)
                    .font(.system(.callout, design: .monospaced).weight(.medium))
                    .textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
                    .frame(width: 220, alignment: .leading)
                    .help(e.key)
                Group {
                    if masked {
                        Text("••••••••").foregroundStyle(.secondary)
                    } else if !long {
                        Text(display.isEmpty ? "(empty)" : display)
                            .foregroundStyle(display.isEmpty ? .tertiary : .primary)
                            .textSelection(.enabled)
                    } else if !open {
                        Text(Self.preview(display))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        // Keeps the column so size + buttons stay aligned.
                        Color.clear.frame(height: 1)
                    }
                }
                .font(.system(.callout, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(Self.sizeLabel(e))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                if long && !masked {
                    Button(open ? "Collapse" : "Expand") {
                        if open { expandedValues.remove(valueID) } else { expandedValues.insert(valueID) }
                    }
                    .controlSize(.small)
                }
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(e.copyText, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help(o.kind == .secret ? "Copy the decoded value" : "Copy the value")
            }
            if long && open && !masked {
                expandedValue(display, entry: e)
            }
        }
    }

    private func expandedValue(_ display: String, entry: ConfigEntry) -> some View {
        let cut = display.count > Self.displayLimit
        let shown = cut ? String(display.prefix(Self.displayLimit)) : display
        return VStack(alignment: .leading, spacing: 4) {
            ScrollView([.vertical, .horizontal]) {
                Text(shown)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 320)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
            if case .binary = entry.value {
                Text("Binary data, shown as base64.").font(.caption2).foregroundStyle(.tertiary)
            }
            if cut {
                Text("Cut at \(Self.displayLimit / 1000)k characters; Copy gets the whole value.")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Value formatting

    /// Text value as shown; JSON objects and arrays are pretty-printed.
    static func displayText(_ e: ConfigEntry) -> String {
        switch e.value {
        case .binary(let b64, _):
            return b64
        case .text(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (t.hasPrefix("{") || t.hasPrefix("[")), t.utf8.count < 2_000_000,
                  let data = t.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let pretty = try? JSONSerialization.data(
                      withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
                  let out = String(data: pretty, encoding: .utf8)
            else { return s }
            return out
        }
    }

    static func isLong(_ s: String) -> Bool {
        s.count > inlineLimit || s.contains("\n")
    }

    static func preview(_ s: String) -> String {
        let first = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return String(first.prefix(inlineLimit)) + "…"
    }

    static func sizeLabel(_ e: ConfigEntry) -> String {
        let n = e.byteCount
        let size = n < 1024 ? "\(n) B" : String(format: "%.1f KiB", Double(n) / 1024)
        if case .binary = e.value { return "binary · \(size)" }
        return size
    }

    // MARK: - Helpers

    private func load() async {
        loading = true
        defer { loading = false; loaded = true }
        do {
            objects = try await kube.listConfigObjects()
            error = nil
            if namespace != Self.allNamespaces, !namespaces.contains(namespace) {
                namespace = Self.allNamespaces
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder
    private func age(_ date: Date?) -> some View {
        if let date {
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                Text(RelativeAge.format(since: date, now: ctx.date))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        } else {
            Text("")
        }
    }

    private func pill(_ title: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }
}
