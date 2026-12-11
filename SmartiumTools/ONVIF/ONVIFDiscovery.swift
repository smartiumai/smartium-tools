//
//  ONVIFDiscovery.swift
//  SmartiumTools
//
//  WS-Discovery (ONVIF): manda um Probe para 239.255.255.250:3702 e lê os
//  ProbeMatch das câmeras da rede local. Só macOS.
//

#if SMARTIUM_APP && os(macOS)

import Darwin
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

// MARK: - Modelo

/// Uma câmera que respondeu ao Probe.
nonisolated struct ONVIFCamera: Identifiable, Hashable, Sendable {
    let endpoint: String
    let name: String
    let hardware: String?
    let xaddr: URL
    let scopes: [String]

    var id: String { endpoint.isEmpty ? xaddr.absoluteString : endpoint }
    var host: String { xaddr.host ?? xaddr.absoluteString }

    /// `onvif://www.onvif.org/name/...` ou o host, quando a câmera não manda nome.
    var displayName: String {
        name.isEmpty ? "Câmera \(host)" : name
    }
}

// MARK: - Descoberta

nonisolated enum ONVIFDiscovery {
    static let multicastHost = "239.255.255.250"
    static let multicastPort: UInt16 = 3702

    /// Procura câmeras ONVIF por `timeout` segundos e devolve as respostas
    /// únicas (por endpoint).
    static func probe(timeout: TimeInterval = 2.5) async -> [ONVIFCamera] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: probeBlocking(timeout: timeout))
            }
        }
    }

    // MARK: Probe

    private static func probeBlocking(timeout: TimeInterval) -> [ONVIFCamera] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        // TTL 4: a rede local do evento costuma ter switches no meio.
        var ttl: UInt8 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        // Loopback ligado para a própria máquina também poder responder
        // (teste local e câmeras no mesmo Mac).
        var loop: UInt8 = 1
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, socklen_t(MemoryLayout<UInt8>.size))

        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = 0
        local.sin_addr.s_addr = 0
        let bound = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(fd, address, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return [] }

        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = multicastPort.bigEndian
        inet_pton(AF_INET, multicastHost, &destination.sin_addr)

        let probe = probeMessage()
        let sent = probe.withCString { text in
            withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    sendto(fd, text, strlen(text), 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent > 0 else { return [] }

        var timeoutValue = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeoutValue, socklen_t(MemoryLayout<timeval>.size))

        var cameras: [String: ONVIFCamera] = [:]
        var buffer = [UInt8](repeating: 0, count: 65_535)
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            var from = sockaddr_storage()
            var fromLength = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        recvfrom(fd, bytes.baseAddress, bytes.count, 0, address, &fromLength)
                    }
                }
            }
            guard count > 0 else { continue }

            let data = Data(buffer.prefix(count))
            for camera in parse(data) {
                cameras[camera.id] = camera
            }
        }

        return cameras.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private static func probeMessage() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" \
        xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" \
        xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" \
        xmlns:dn="http://www.onvif.org/ver10/network/wsdl">
          <e:Header>
            <w:MessageID>uuid:\(UUID().uuidString)</w:MessageID>
            <w:To e:mustUnderstand="true">urn:schemas-xmlsoap-org:ws:2005:04:discovery</w:To>
            <w:Action e:mustUnderstand="true">http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</w:Action>
          </e:Header>
          <e:Body>
            <d:Probe>
              <d:Types>dn:NetworkVideoTransmitter</d:Types>
            </d:Probe>
          </e:Body>
        </e:Envelope>
        """
    }

    // MARK: Resposta

    private static func parse(_ data: Data) -> [ONVIFCamera] {
        guard let document = try? XMLDocument(data: data, options: []) else { return [] }
        let matches = (try? document.nodes(forXPath: "//*[local-name()='ProbeMatch']")) ?? []

        return matches.compactMap { match in
            let rawXAddrs = (try? match.nodes(forXPath: ".//*[local-name()='XAddrs']").first?.stringValue) ?? nil
            let addresses = (rawXAddrs ?? "")
                .split(whereSeparator: \.isWhitespace)
                .compactMap { URL(string: String($0)) }
                .filter { $0.scheme == "http" || $0.scheme == "https" }
            guard let xaddr = addresses.first else { return nil }

            let rawScopes = (try? match.nodes(forXPath: ".//*[local-name()='Scopes']").first?.stringValue) ?? nil
            let scopes = (rawScopes ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            let endpoint = (try? match.nodes(forXPath: ".//*[local-name()='Address']").first?.stringValue) ?? nil

            return ONVIFCamera(
                endpoint: endpoint ?? "",
                name: scopeValue("name", in: scopes) ?? "",
                hardware: scopeValue("hardware", in: scopes),
                xaddr: xaddr,
                scopes: scopes
            )
        }
    }

    /// Valor de um escopo ONVIF (`onvif://www.onvif.org/name/Portao`).
    private static func scopeValue(_ key: String, in scopes: [String]) -> String? {
        let prefix = "onvif://www.onvif.org/\(key)/"
        guard let scope = scopes.first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let raw = String(scope.dropFirst(prefix.count))
        return raw.removingPercentEncoding?.replacingOccurrences(of: "_", with: " ")
    }
}

#endif
