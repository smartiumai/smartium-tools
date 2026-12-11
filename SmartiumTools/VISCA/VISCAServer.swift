//
//  VISCAServer.swift
//  SmartiumTools
//
//  VISCA over IP (UDP 52381): entrada do Wirecast e de controladores
//  Lumens/Sony. Só pan, tilt e velocidade; sem zoom, foco ou exposição.
//

#if SMARTIUM_APP && os(macOS)

import Darwin
import Foundation

nonisolated final class VISCAServer: @unchecked Sendable {
    var onCommand: (@Sendable (PTZCommand) -> Void)?
    /// running, endereço "IP:52381", erro.
    var onState: (@Sendable (Bool, String?, String?) -> Void)?

    private let queue = DispatchQueue(label: "dev.smartium.visca.server")
    private let port: UInt16 = 52381
    private var socketFD: Int32 = -1
    private var source: DispatchSourceRead?
    private var motionTimer: DispatchSourceTimer?
    private var velocity = (x: 0.0, y: 0.0)
    private var target = (x: 0.0, y: 0.0)
    private var presets: [UInt8: (x: Double, y: Double)] = [:]

    private let maxPanDegreesPerSecond = 15.0
    private let maxTiltDegreesPerSecond = 15.0
    private let panRange = 180.0
    private let tiltRange = 90.0

    func start() {
        queue.async { [weak self] in
            guard let self, self.socketFD < 0 else { return }
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else {
                self.onState?(false, nil, "Não foi possível abrir o UDP do VISCA.")
                return
            }

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = self.port.bigEndian
            address.sin_addr.s_addr = 0
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                self.onState?(false, nil, "UDP \(self.port) ocupado.")
                return
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            source.setEventHandler { [weak self] in
                self?.receive(on: fd)
            }
            source.setCancelHandler { close(fd) }
            source.resume()

            self.socketFD = fd
            self.source = source
            let host = localIPv4() ?? "localhost"
            self.onState?(true, "\(host):\(self.port)", nil)
        }
    }

    /// Ponto de partida dos movimentos contínuos: a posição atual do gimbal.
    func adopt(pan: Double, tilt: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            self.target = (
                min(1, max(-1, pan / self.panRange)),
                min(1, max(-1, tilt / self.tiltRange))
            )
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopMotion()
            self.source?.cancel()
            self.source = nil
            self.socketFD = -1
            self.onState?(false, nil, nil)
        }
    }

    // MARK: Recepção

    private func receive(on fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_storage()
        var fromLength = socklen_t(MemoryLayout<sockaddr_storage>.size)

        let count = buffer.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &fromLength)
                }
            }
        }
        guard count > 0 else { return }

        var packet = Array(buffer.prefix(count))
        var sequence: UInt32 = 0
        var isEncapsulated = false

        if packet.count >= 8, packet[0] == 0x01, packet[1] == 0x00 || packet[1] == 0x10 {
            isEncapsulated = true
            let length = Int(packet[2]) << 8 | Int(packet[3])
            sequence = UInt32(packet[4]) << 24 | UInt32(packet[5]) << 16 | UInt32(packet[6]) << 8 | UInt32(packet[7])
            guard packet.count >= 8 + length else { return }
            packet = Array(packet[8..<(8 + length)])
        }

        guard let reply = handle(packet) else { return }
        let datagram = isEncapsulated ? encapsulated(reply, sequence: sequence) : Data(reply)
        _ = withUnsafePointer(to: &from) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                datagram.withUnsafeBytes { bytes in
                    sendto(fd, bytes.baseAddress, bytes.count, 0, address, fromLength)
                }
            }
        }
    }

    // MARK: VISCA

    /// Devolve o payload de resposta, se houver.
    private func handle(_ payload: [UInt8]) -> [UInt8]? {
        guard payload.count >= 4, payload.last == 0xFF else { return nil }

        // 81 01 06 01 VV WW YY ZZ FF — pan/tilt drive
        if payload.count >= 9, payload[0] == 0x81, payload[1] == 0x01,
           payload[2] == 0x06, payload[3] == 0x01 {
            let panSpeed = Double(payload[4]) / 24
            let tiltSpeed = Double(payload[5]) / 24
            let panDirection = payload[6]
            let tiltDirection = payload[7]

            let x: Double = panDirection == 0x01 ? -1 : panDirection == 0x02 ? 1 : 0
            let y: Double = tiltDirection == 0x01 ? 1 : tiltDirection == 0x02 ? -1 : 0
            let speed = max(panSpeed, tiltSpeed)

            if x == 0, y == 0 {
                stopMotion()
                onCommand?(.stopped)
            } else {
                // A velocidade VISCA (1–24) entra na integração, não só no BLE.
                velocity = (x * speed, y * speed)
                startMotion(speed: speed)
            }
            return nil
        }

        // 81 01 04 3F cc pp FF — presets (0 reset, 1 recall, 2 set)
        if payload.count >= 7, payload[0] == 0x81, payload[1] == 0x01,
           payload[2] == 0x04, payload[3] == 0x3F {
            let action = payload[4]
            let preset = payload[5]
            switch action {
            case 0x00:
                presets[preset] = nil
            case 0x01:
                if let position = presets[preset] {
                    stopMotion()
                    target = position
                    onCommand?(PTZCommand(kind: .absolute, pan: position.x, tilt: position.y, speed: 1))
                }
            case 0x02:
                presets[preset] = target
            default:
                break
            }
            return [0x90, 0x41, 0xFF]
        }

        // 81 09 06 12 FF — posição pan/tilt
        if payload == [0x81, 0x09, 0x06, 0x12, 0xFF] {
            return [0x90, 0x50] + viscaPosition(target.x) + viscaPosition(target.y) + [0xFF]
        }

        // 81 09 04 47 FF — posição do zoom (sem zoom: zero)
        if payload == [0x81, 0x09, 0x04, 0x47, 0xFF] {
            return [0x90, 0x50, 0x00, 0x00, 0x00, 0x00, 0xFF]
        }

        return nil
    }

    private func viscaPosition(_ normalized: Double) -> [UInt8] {
        let value = Int16(max(-1, min(1, normalized)) * 32_767)
        let raw = UInt16(bitPattern: value)
        return [
            UInt8((raw >> 12) & 0x0F),
            UInt8((raw >> 8) & 0x0F),
            UInt8((raw >> 4) & 0x0F),
            UInt8(raw & 0x0F),
        ]
    }

    private func encapsulated(_ payload: [UInt8], sequence: UInt32) -> Data {
        let length = UInt16(payload.count)
        var data = Data([0x01, 0x11, UInt8(length >> 8), UInt8(length & 0xFF)])
        data.append(contentsOf: [
            UInt8((sequence >> 24) & 0xFF),
            UInt8((sequence >> 16) & 0xFF),
            UInt8((sequence >> 8) & 0xFF),
            UInt8(sequence & 0xFF),
        ])
        data.append(contentsOf: payload)
        return data
    }

    // MARK: Movimento

    private func startMotion(speed: Double) {
        motionTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let dt = 0.1
            self.target.x = min(1, max(-1,
                self.target.x + self.velocity.x * (self.maxPanDegreesPerSecond / self.panRange) * dt
            ))
            self.target.y = min(1, max(-1,
                self.target.y + self.velocity.y * (self.maxTiltDegreesPerSecond / self.tiltRange) * dt
            ))
            self.onCommand?(PTZCommand(
                kind: .absolute,
                pan: self.target.x,
                tilt: self.target.y,
                speed: min(1, max(0.02, speed))
            ))
        }
        timer.resume()
        motionTimer = timer
    }

    private func stopMotion() {
        motionTimer?.cancel()
        motionTimer = nil
        velocity = (0, 0)
    }
}

// MARK: - IP local

/// Primeiro IPv4 de rede, preferindo a Wi-Fi/Ethernet (en0).
nonisolated func localIPv4() -> String? {
    var addresses: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
    defer { freeifaddrs(addresses) }

    var fallback: String?
    var pointer: UnsafeMutablePointer<ifaddrs>? = first
    while let current = pointer {
        defer { pointer = current.pointee.ifa_next }
        guard let address = current.pointee.ifa_addr,
              address.pointee.sa_family == UInt8(AF_INET) else { continue }
        let name = String(cString: current.pointee.ifa_name)
        guard name != "lo0" else { continue }

        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(
            address,
            socklen_t(address.pointee.sa_len),
            &host,
            socklen_t(host.count),
            nil,
            0,
            NI_NUMERICHOST
        ) == 0 else { continue }

        let ip = String(cString: host)
        guard !ip.hasPrefix("169.254") else { continue }
        if name == "en0" { return ip }
        if fallback == nil { fallback = ip }
    }
    return fallback
}

#endif
