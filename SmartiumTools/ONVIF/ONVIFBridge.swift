//
//  ONVIFBridge.swift
//  SmartiumTools
//
//  Ponte ONVIF/VISCA → gimbal: sobe as entradas de rede e converte pan, tilt
//  e velocidade em comandos Bluetooth do SLF-10. A interface mora na aba
//  Desautomação; não é uma ferramenta separada.
//

#if SMARTIUM_APP && os(macOS)

import Foundation
import Observation

@Observable
final class ONVIFBridgeModel {
    static let shared = ONVIFBridgeModel()

    private(set) var onvifRunning = false
    private(set) var viscaRunning = false
    private(set) var isStarting = false
    private(set) var address = ""
    private(set) var viscaAddress = ""
    private(set) var error: String?
    private(set) var viscaError: String?
    private(set) var last = PTZCommand.stopped
    private(set) var lastAt: Date?

    @ObservationIgnored private let server = ONVIFServer()
    @ObservationIgnored private let visca = VISCAServer()
    @ObservationIgnored private var wired = false
    @ObservationIgnored private var adoptTask: Task<Void, Never>?
    @ObservationIgnored private var adoptedForConnection = false

    var isRunning: Bool { onvifRunning || viscaRunning }
    var panDegrees: Double { last.pan * 180 }
    var tiltDegrees: Double { last.tilt * 90 }
    var speedPercent: Double { last.speed * 100 }

    func start() {
        wire()
        guard !onvifRunning, !viscaRunning, !isStarting else { return }
        isStarting = true
        error = nil
        viscaError = nil
        // O gimbal é o destino: sobe junto com as entradas de rede.
        GimbalModel.shared.start()
        server.start()
        visca.start()
        startPositionWatch()
    }

    func stop() {
        adoptTask?.cancel()
        adoptTask = nil
        adoptedForConnection = false
        server.stop()
        visca.stop()
        onvifRunning = false
        viscaRunning = false
        isStarting = false
    }

    private func wire() {
        guard !wired else { return }
        wired = true

        server.onState = { [weak self] running, address, error in
            Task { @MainActor in
                guard let self else { return }
                self.onvifRunning = running
                self.isStarting = false
                if let address { self.address = address }
                self.error = error
            }
        }
        visca.onState = { [weak self] running, address, error in
            Task { @MainActor in
                guard let self else { return }
                self.viscaRunning = running
                self.isStarting = false
                if let address { self.viscaAddress = address }
                self.viscaError = error
            }
        }

        server.onCommand = { [weak self] command in
            Task { @MainActor in self?.receive(command) }
        }
        visca.onCommand = { [weak self] command in
            Task { @MainActor in self?.receive(command) }
        }
    }

    /// Quando o gimbal conecta e adota a posição, os servidores passam a
    /// contar pan/tilt a partir dela.
    private func startPositionWatch() {
        adoptTask?.cancel()
        adoptTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let gimbal = GimbalModel.shared
                if gimbal.phase == .connected, gimbal.isPositionAdopted, !self.adoptedForConnection {
                    self.server.adopt(pan: gimbal.livePan, tilt: gimbal.liveTilt)
                    self.visca.adopt(pan: gimbal.livePan, tilt: gimbal.liveTilt)
                    self.adoptedForConnection = true
                } else if gimbal.phase != .connected {
                    self.adoptedForConnection = false
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func receive(_ command: PTZCommand) {
        let previous = last
        last = command
        lastAt = .now

        switch command.kind {
        case .absolute:
            GimbalModel.shared.applyONVIF(
                pan: command.pan * 180,
                tilt: command.tilt * 90,
                speed: command.speed * 100
            )
        case .stop:
            // Mantém pan/tilt na tela; só a velocidade vai a zero.
            last = PTZCommand(kind: .absolute, pan: previous.pan, tilt: previous.tilt, speed: 0)
            GimbalModel.shared.stopONVIF()
        }
    }
}

#endif
