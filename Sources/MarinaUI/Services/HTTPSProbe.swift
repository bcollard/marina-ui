import Foundation
import Network
import Security

/// What an HTTPS endpoint actually serves, judged the way a browser on this
/// Mac would: the certificate the server sends, evaluated against the Mac's
/// trust store for the host name. Whoever issued it (marina's local CA,
/// cert-manager with Let's Encrypt, a Gateway listener, the app itself) makes
/// no difference.
struct HTTPSResult: Sendable, Hashable {
    enum Verdict: Sendable, Hashable {
        /// Trusted for this host name.
        case trusted
        /// A certificate the Mac trusts, but for other names.
        case nameMismatch
        /// Self-signed, unknown CA, expired…
        case untrusted
        /// The port answers, but not with TLS (plain HTTP, most often).
        case noTLS
        /// No connection: the name doesn't resolve, or nothing listens.
        case unreachable
    }

    let verdict: Verdict
    /// The leaf certificate's subject summary, e.g. `*.runlocal.dev`.
    var subject: String? = nil
    /// The issuing certificate's subject, or nil for a self-signed leaf.
    var issuer: String? = nil
    /// The chain's root, when it differs from the issuer (Let's Encrypt's
    /// "YE1" intermediate → "ISRG Root X1").
    var root: String? = nil
    var notAfter: Date? = nil
    /// macOS's reason, when not trusted.
    var reason: String? = nil

    var isTrusted: Bool { verdict == .trusted }
}

enum HTTPSProbe {
    static func probe(host: String, port: Int, timeout: TimeInterval = 5) async -> HTTPSResult {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return HTTPSResult(verdict: .unreachable)
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<HTTPSResult, Never>) in
            let box = ResultBox()
            let queue = DispatchQueue(label: "https-probe-\(host):\(port)")
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                box.set(evaluate(sec_trust_copy_ref(trust).takeRetainedValue(), host: host))
                complete(true) // finish the handshake: we only inspect
            }, queue)
            let params = NWParameters(tls: tls)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if box.finish() {
                        conn.cancel()
                        cont.resume(returning: box.result ?? HTTPSResult(verdict: .noTLS))
                    }
                case .failed(let error), .waiting(let error):
                    if box.finish() {
                        conn.cancel()
                        if let r = box.result {
                            cont.resume(returning: r)
                        } else if case .tls = error {
                            cont.resume(returning: HTTPSResult(verdict: .noTLS, reason: error.localizedDescription))
                        } else {
                            cont.resume(returning: HTTPSResult(verdict: .unreachable, reason: error.localizedDescription))
                        }
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if box.finish() {
                    conn.cancel()
                    cont.resume(returning: box.result ?? HTTPSResult(verdict: .noTLS, reason: "No TLS handshake within \(Int(timeout)) s"))
                }
            }
        }
    }

    /// Evaluates the server's chain for `host`, then without a host name to
    /// tell "wrong name" from "not trusted at all".
    private static func evaluate(_ trust: SecTrust, host: String) -> HTTPSResult {
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        let leaf = chain.first
        let subject = leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? }
        let issuer = chain.count > 1 ? SecCertificateCopySubjectSummary(chain[1]) as String? : nil
        let root = chain.count > 2 ? SecCertificateCopySubjectSummary(chain[chain.count - 1]) as String? : nil
        var notAfter: Date?
        if #available(macOS 15.0, *), let leaf {
            notAfter = SecCertificateCopyNotValidAfterDate(leaf) as Date?
        }

        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) {
            return HTTPSResult(verdict: .trusted, subject: subject, issuer: issuer, root: root, notAfter: notAfter)
        }
        let reason = (error as Error?)?.localizedDescription
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, nil))
        let trustedForSomeName = SecTrustEvaluateWithError(trust, nil)
        return HTTPSResult(verdict: trustedForSomeName ? .nameMismatch : .untrusted,
                           subject: subject, issuer: issuer, root: root, notAfter: notAfter, reason: reason)
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var value: HTTPSResult?

    var result: HTTPSResult? { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ r: HTTPSResult) { lock.lock(); value = r; lock.unlock() }
    func finish() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
