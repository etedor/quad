import dnssd
import Foundation
import Network
import Observation
import os

/// Quad servers announced by DNS-SD as `_quad._tcp`, in the system's default browse domains, so
/// unicast records in the search domain count as well as multicast ones.
@MainActor
@Observable
public final class ServerBrowser {
    public struct Found: Equatable, Identifiable {
        public let name: String
        public let url: URL
        public var id: String { name }
    }

    public private(set) var found: [Found] = []

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var resolving: [String: Resolve] = [:]
    nonisolated private static let log = Logger(subsystem: "net.et42.quad", category: "discovery")

    public init() {}

    public func start() {
        guard browser == nil else { return }
        // NWBrowser lists the services; their SRV host and port come from DNSServiceResolve, since a
        // connection's endpoint would give an address, and https needs the host name
        let b = NWBrowser(for: .bonjour(type: "_quad._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let services: [(String, String, String)] = results.compactMap {
                if case let .service(name, type, domain, _) = $0.endpoint { return (name, type, domain) }
                return nil
            }
            Task { @MainActor in self?.update(services) }
        }
        b.stateUpdateHandler = { state in Self.log.notice("browser \(String(describing: state), privacy: .public)") }
        b.start(queue: .main)
        browser = b
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        resolving.values.forEach { $0.cancel() }
        resolving = [:]
    }

    private func update(_ services: [(name: String, type: String, domain: String)]) {
        let names = Set(services.map(\.name))
        found.removeAll { !names.contains($0.name) }
        for s in services where resolving[s.name] == nil && !found.contains(where: { $0.name == s.name }) {
            resolving[s.name] = Resolve(name: s.name, type: s.type, domain: s.domain) { [weak self] url in
                guard let self else { return }
                self.resolving[s.name] = nil
                guard let url else { return }
                self.found.removeAll { $0.name == s.name }
                self.found.append(Found(name: s.name, url: url))
                self.found.sort { $0.name < $1.name }
            }
        }
    }
}

/// One DNSServiceResolve: the SRV host and port, and the TXT scheme and path.
private final class Resolve {
    private var ref: DNSServiceRef?
    private let done: (URL?) -> Void

    init(name: String, type: String, domain: String, done: @escaping (URL?) -> Void) {
        self.done = done
        let context = Unmanaged.passUnretained(self).toOpaque()
        let err = DNSServiceResolve(&ref, 0, 0, name, type, domain, { _, _, _, err, _, host, port, txtLen, txt, context in
            guard let context else { return }
            let me = Unmanaged<Resolve>.fromOpaque(context).takeUnretainedValue()
            guard err == kDNSServiceErr_NoError, let host else { return me.finish(nil) }
            func value(_ key: String) -> String? {
                var len: UInt8 = 0
                guard let p = TXTRecordGetValuePtr(txtLen, txt, key, &len) else { return nil }
                return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(len)), as: UTF8.self)
            }
            // the port arrives in network byte order
            let url = ServerURL.from(
                host: String(cString: host), port: Int(UInt16(bigEndian: port)),
                scheme: value("scheme"), path: value("path")
            )
            me.finish(url)
        }, context)
        guard err == kDNSServiceErr_NoError, let ref else {
            done(nil)
            return
        }
        DNSServiceSetDispatchQueue(ref, .main)
    }

    private func finish(_ url: URL?) {
        cancel()
        done(url)
    }

    func cancel() {
        if let ref { DNSServiceRefDeallocate(ref) }
        ref = nil
    }
}
