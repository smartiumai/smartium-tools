//
//  PTZBridge.swift
//  SmartiumTools
//
//  Ponte VISCA → gimbal: sobe a entrada VISCA over IP e converte pan, tilt e
//  velocidade em comandos Bluetooth do SLF-10. A interface mora na aba
//  Desautomação; VISCA não é uma ferramenta separada.
//

#if SMARTIUM_APP && os(macOS)

import Foundation
import Observation

@Observable
final class PTZBridgeModel {
    static let shared = PTZBridgeModel()

    private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var address = ""
    private(set) var error: String?
    private(set) var last = PTZCommand.stopped
    private(set) var lastAt: Date?

    @ObservationIgnored private let visca = VISCAServer()
    @ObservationIgnored private var wired = false
    @ObservationIgnored private var adoptTask: Task<Void, Never>?
    @ObservationIgnored private var adoptedForConnection = false

    var panDegrees: Double { last.pan * 180 }
    var tiltDegrees: Double { last.tilt * 90 }
    var speedPercent: Double { last.speed * 100 }

    func start() {
        wire()
        guard !isRunning, !isStarting else { return }
        isStarting = true
        error = nil
        // O gimbal é o destino: sobe junto com a entrada VISCA.
        GimbalModel.shared.start()
        visca.start()
        startPositionWatch()
    }

    func stop() {
        adoptTask?.cancel()
        adoptTask = nil
        adoptedForConnection = false
        visca.stop()
        isRunning = false
        isStarting = false
    }

    private func wire() {
        guard !wired else { return }
        wired = true

        visca.onState = { [weak self] running, address, error in
            Task { @MainActor in
                guard let self else { return }
                self.isRunning = running
                self.isStarting = false
                if let address { self.address = address }
                self.error = error
            }
        }
        visca.onCommand = { [weak self] command in
            Task { @MainActor in self?.receive(command) }
        }
    }

    /// Quando o gimbal conecta e adota a posição, o VISCA passa a contar
    /// pan/tilt a partir dela (senão o primeiro comando puxaria para o centro).
    private func startPositionWatch() {
        adoptTask?.cancel()
        adoptTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let gimbal = GimbalModel.shared
                if gimbal.phase == .connected, gimbal.isPositionAdopted, !self.adoptedForConnection {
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
            GimbalModel.shared.applyPTZ(
                pan: command.pan * 180,
                tilt: command.tilt * 90,
                speed: command.speed * 100
            )
        case .stop:
            // Mantém pan/tilt na tela; só a velocidade vai a zero.
            last = PTZCommand(kind: .absolute, pan: previous.pan, tilt: previous.tilt, speed: 0)
            GimbalModel.shared.stopPTZ()
        }
    }
}

#endif
