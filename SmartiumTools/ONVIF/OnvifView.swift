//
//  OnvifView.swift
//  SmartiumTools
//
//  Aba ONVIF (Mac): o Mac é um dispositivo ONVIF de entrada. Recebe pan,
//  tilt e velocidade por SOAP e manda esses três parâmetros ao gimbal por
//  Bluetooth. Não controla câmera nenhuma.
//

#if SMARTIUM_APP && os(macOS)

import AppKit
import Observation
import SwiftUI

// MARK: - Ponte ONVIF → gimbal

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

    var subtitle: String {
        if let error { return error }
        if isRunning { return "Recebendo PTZ · gimbal por Bluetooth" }
        if isStarting { return "Abrindo o servidor ONVIF…" }
        return "Servidor parado"
    }

    var headerStatus: StHeaderStatus {
        isRunning ? .active : .ready
    }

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

// MARK: - Tela

struct OnvifView: View {
    private var model = ONVIFBridgeModel.shared
    private var gimbal = GimbalModel.shared

    var body: some View {
        StAdaptiveToolLayout(tool: .onvif, tag: "ONVIF") { size in
            OnvifHero(size: size, running: model.isRunning)
        } controls: {
            StToolHeader(
                title: "ONVIF",
                subtitle: model.subtitle,
                tool: .onvif,
                status: model.headerStatus
            )

            serverField
            addressCard
            commandCard
            gimbalCard
        }
        .task { model.start() }
    }

    private var serverField: some View {
        StField("Entrada ONVIF", hint: "Só pan, tilt e velocidade · sem saída para a rede") {
            HStack(spacing: 12) {
                Toggle("Receber ONVIF", isOn: Binding(
                    get: { model.isRunning || model.isStarting },
                    set: { $0 ? model.start() : model.stop() }
                ))
                .toggleStyle(.switch)
                .tint(StTool.onvif.tone)

                Spacer(minLength: 0)

                Text(":8080")
                    .font(StFont.code(12))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.55))
            }
            .padding(.horizontal, 16)
        }
    }

    private var addressCard: some View {
        StCard(padding: 16, spacing: 8) {
            HStack {
                Text("Endereço do dispositivo")
                    .font(StFont.body(13, .semibold))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.78))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.address, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .disabled(model.address.isEmpty)
                .accessibilityLabel("Copiar endereço ONVIF")
            }

            Text(model.address.isEmpty ? "http://\(localIPv4() ?? "localhost"):8080/onvif/device_service" : model.address)
                .font(StFont.code(12))
                .foregroundStyle(model.isRunning ? StTool.onvif.tone : Color.stTextPrimary.opacity(0.55))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if let error = model.error {
                Text(error)
                    .font(StFont.body(12))
                    .foregroundStyle(StTool.voice.tone)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var commandCard: some View {
        StCard(padding: 16, spacing: 10) {
            HStack {
                Text("Último comando")
                    .font(StFont.body(13, .semibold))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.78))
                Spacer()
                if let lastAt = model.lastAt {
                    Text(lastAt.formatted(.dateTime.hour().minute().second()))
                        .font(StFont.code(11))
                        .foregroundStyle(Color.stTextPrimary.opacity(0.5))
                }
            }

            if model.lastAt == nil {
                Text("Aguardando o primeiro ContinuousMove/AbsoluteMove.")
                    .font(StFont.body(12))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.55))
            } else {
                HStack(spacing: 18) {
                    value("PAN", String(format: "%.1f°", model.panDegrees))
                    value("TILT", String(format: "%.1f°", model.tiltDegrees))
                    value("VEL.", "\(Int(model.speedPercent.rounded()))%")
                }
            }
        }
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(StFont.body(10, .bold))
                .tracking(0.8)
                .foregroundStyle(Color.stTextPrimary.opacity(0.5))
            Text(text)
                .font(StFont.code(16))
                .foregroundStyle(Color.stTextPrimary)
                .monospacedDigit()
        }
    }

    private var gimbalCard: some View {
        StCard(.tinted(.gimbal, strength: 0.10), padding: 16, spacing: 8) {
            HStack {
                Circle()
                    .fill(gimbalColor)
                    .frame(width: 8, height: 8)
                Text(gimbalLabel)
                    .font(StFont.body(13, .semibold))
                    .foregroundStyle(Color.stTextPrimary)
                Spacer()
                Text("\(gimbal.livePan, format: .number.precision(.fractionLength(1)))° · \(gimbal.liveTilt, format: .number.precision(.fractionLength(1)))°")
                    .font(StFont.code(11))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.55))
                    .monospacedDigit()
            }
            Text("O ONVIF entra aqui e sai como Bluetooth para o SLF-10.")
                .font(StFont.body(12))
                .foregroundStyle(Color.stTextPrimary.opacity(0.55))
        }
    }

    private var gimbalLabel: String {
        switch gimbal.phase {
        case .searching: "Gimbal: procurando…"
        case .connected: "Gimbal: conectado (SLF-10)"
        case .unavailable: "Gimbal: não encontrado"
        }
    }

    private var gimbalColor: Color {
        switch gimbal.phase {
        case .searching: StTool.fx.tone
        case .connected: StTool.timer.tone
        case .unavailable: StTool.voice.tone
        }
    }
}

// MARK: - Hero

private struct OnvifHero: View {
    let size: CGFloat
    let running: Bool

    var body: some View {
        let side = min(size, 300)
        let shape = RoundedRectangle(cornerRadius: StRadius.card, style: .continuous)
        ZStack {
            shape.fill(StTool.onvif.opacity(0.10))
            shape.strokeBorder(StTool.onvif.opacity(0.22), lineWidth: 1)

            VStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: side * 0.19, weight: .semibold))
                    .foregroundStyle(StTool.onvif.tone)
                    .shadow(color: StTool.onvif.opacity(0.55), radius: 15)

                Text("ONVIF → Gimbal")
                    .font(StFont.body(side * 0.075, .bold))
                    .foregroundStyle(Color.stTextPrimary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(running ? StTool.timer.tone : StTool.voice.tone)
                        .frame(width: 7, height: 7)
                    Text(running ? "recebendo na porta 8080" : "servidor parado")
                        .font(StFont.body(12, .semibold))
                        .foregroundStyle(Color.stTextPrimary.opacity(0.6))
                }
            }
        }
        .frame(width: side, height: side * 0.72)
    }
}

#endif
