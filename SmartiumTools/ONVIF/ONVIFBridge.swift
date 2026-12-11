//
//  ONVIFBridge.swift
//  SmartiumTools
//
//  Ponte ONVIF → gimbal: sobe o servidor de entrada e converte pan, tilt e
//  velocidade em comandos Bluetooth do SLF-10. A interface mora na aba
//  Desautomação; ONVIF não é uma ferramenta separada.
//

#if SMARTIUM_APP && os(macOS)

import Foundation
import Observation

@Observable
final class ONVIFBridgeModel {
    static let shared = ONVIFBridgeModel()

    private(set) var isRunning = false
    private(set) var isStarting = false
    private(set) var address = ""
    private(set) var error: String?
    private(set) var last = ONVIFPTZCommand.stopped
    private(set) var lastAt: Date?

    @ObservationIgnored private let server = ONVIFServer()
    @ObservationIgnored private var wired = false

    var panDegrees: Double { last.pan * 180 }
    var tiltDegrees: Double { last.tilt * 90 }
    var speedPercent: Double { last.speed * 100 }

    func start() {
        wire()
        guard !isRunning, !isStarting else { return }
        isStarting = true
        error = nil
        // O gimbal é o destino: sobe junto com a entrada ONVIF.
        GimbalModel.shared.start()
        server.start()
    }

    func stop() {
        server.stop()
        isRunning = false
        isStarting = false
    }

    private func wire() {
        guard !wired else { return }
        wired = true

        server.onState = { [weak self] running, address, error in
            Task { @MainActor in
                guard let self else { return }
                self.isRunning = running
                self.isStarting = false
                if let address { self.address = address }
                self.error = error
            }
        }

        server.onCommand = { [weak self] command in
            Task { @MainActor in
                self?.receive(command)
            }
        }
    }

    private func receive(_ command: ONVIFPTZCommand) {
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
            last = ONVIFPTZCommand(kind: .absolute, pan: last.pan, tilt: last.tilt, speed: 0)
            GimbalModel.shared.stopONVIF()
        }
    }
}

#endif
