//
//  CameraView.swift
//  SmartiumTools
//
//  Aba Câmeras (Mac): WS-Discovery acha as câmeras ONVIF da rede e a câmera
//  escolhida ganha PTZ com o mesmo painel de velocidade do Desautomação.
//

#if SMARTIUM_APP && os(macOS)

import AppKit
import Observation
import SwiftUI

// MARK: - Modelo

@Observable
final class ONVIFCameraModel {
    static let shared = ONVIFCameraModel()

    private(set) var cameras: [ONVIFCamera] = []
    private(set) var isScanning = false
    private(set) var isConnecting = false
    private(set) var isPTZReady = false
    private(set) var connection = "Nenhuma busca ainda"
    private(set) var ptzHost: String?
    private(set) var snapshot: NSImage?

    var selectedID: String?
    var username = ""
    var password = ""
    /// Mesmo controle do Desautomação: 0% devagar · 100% rápido.
    var speed: Double = 60

    @ObservationIgnored private var client: ONVIFClient?
    @ObservationIgnored private var moveGeneration = 0
    @ObservationIgnored private var padTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var padVector = CGPoint.zero
    @ObservationIgnored private var lastPadSend = Date.distantPast

    var selectedCamera: ONVIFCamera? {
        cameras.first { $0.id == selectedID }
    }

    var subtitle: String {
        if isScanning { return "Procurando câmeras ONVIF na rede…" }
        if isConnecting { return "Conectando ao PTZ…" }
        if isPTZReady, let ptzHost { return "PTZ pronto · \(ptzHost)" }
        if cameras.isEmpty { return connection }
        return "\(cameras.count) \(cameras.count == 1 ? "câmera" : "câmeras") · \(connection)"
    }

    var headerStatus: StHeaderStatus {
        if isPTZReady { return .active }
        if !cameras.isEmpty { return .configured }
        return .ready
    }

    // MARK: Busca

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        connection = "Procurando…"
        Task {
            let found = await ONVIFDiscovery.probe()
            cameras = found
            isScanning = false
            connection = found.isEmpty ? "Nenhuma câmera respondeu" : "Busca concluída"
            if let selectedID, !found.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
                isPTZReady = false
                client = nil
            }
            if selectedID == nil, let first = found.first {
                select(first)
            }
        }
    }

    // MARK: Conexão

    func select(_ camera: ONVIFCamera) {
        selectedID = camera.id
        isPTZReady = false
        isConnecting = true
        ptzHost = nil
        snapshot = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        connection = "Conectando…"
        let client = ONVIFClient(deviceXAddr: camera.xaddr)
        self.client = client
        connect(client, to: camera.id)
    }

    func reconnect() {
        guard let camera = selectedCamera else { return }
        select(camera)
    }

    private func connect(_ client: ONVIFClient, to id: String) {
        let user = username
        let pass = password
        Task {
            do {
                let session = try await client.prepare(username: user, password: pass)
                guard selectedID == id else { return }
                ptzHost = session.ptzHost
                isPTZReady = session.ptzHost != nil
                isConnecting = false
                connection = session.ptzHost == nil
                    ? "Conectado · sem PTZ (só preview)"
                    : "Conectado · perfil \(session.profileToken)"
                startSnapshotLoop(client: client, id: id)
            } catch {
                guard selectedID == id else { return }
                isConnecting = false
                isPTZReady = false
                connection = error.localizedDescription
            }
        }
    }

    // MARK: Preview

    /// Um snapshot novo a cada 2 s; é o preview barato antes do RTSP.
    private func startSnapshotLoop(client: ONVIFClient, id: String) {
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            while !Task.isCancelled {
                if let data = try? await client.snapshot(),
                   let image = NSImage(data: data),
                   self?.selectedID == id {
                    self?.snapshot = image
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: PTZ

    /// Começa o movimento contínuo do pad; o vetor é atualizado no arrasto e
    /// reenviado a cada 150 ms com a velocidade do painel.
    func beginPad() {
        guard let client, isPTZReady else { return }
        padVector = .zero
        lastPadSend = .distantPast
        moveGeneration += 1
        let generation = moveGeneration
        padTask?.cancel()
        padTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.moveGeneration == generation else { return }
                let vector = self.padVector
                if abs(vector.x) > 0.05 || abs(vector.y) > 0.05 {
                    try? await client.continuousMove(
                        pan: vector.x,
                        tilt: vector.y,
                        speed: self.speed
                    )
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    func updatePad(_ vector: CGPoint) {
        padVector = vector
        guard abs(vector.x) > 0.05 || abs(vector.y) > 0.05, let client else { return }
        // Manda já no primeiro arrasto; o loop abaixo mantém a 150 ms.
        guard Date().timeIntervalSince(lastPadSend) > 0.12 else { return }
        lastPadSend = .now
        let speed = speed
        Task {
            try? await client.continuousMove(pan: vector.x, tilt: vector.y, speed: speed)
        }
    }

    func endPad() {
        guard let client else { return }
        padVector = .zero
        moveGeneration += 1
        padTask?.cancel()
        padTask = nil
        Task { await client.stop() }
    }

    func stop() {
        guard let client else { return }
        padVector = .zero
        moveGeneration += 1
        padTask?.cancel()
        padTask = nil
        Task { await client.stop() }
    }
}

// MARK: - Tela

struct CameraView: View {
    private var model = ONVIFCameraModel.shared

    var body: some View {
        @Bindable var model = model
        StAdaptiveToolLayout(tool: .camera, tag: "Câmeras") { size in
            CameraHero(
                size: size,
                count: model.cameras.count,
                isScanning: model.isScanning,
                snapshot: model.snapshot
            )
        } controls: {
            StToolHeader(
                title: "Câmeras",
                subtitle: model.subtitle,
                tool: .camera,
                status: model.headerStatus
            )

            searchField
            if model.cameras.isEmpty {
                emptyState
            } else {
                cameraList
            }
            if let camera = model.selectedCamera {
                cameraPanel(camera)
            }
        }
        .task {
            if model.cameras.isEmpty { model.scan() }
        }
    }

    // MARK: Busca

    private var searchField: some View {
        StField("WS-Discovery", hint: "Multicast 239.255.255.250:3702 · só câmeras ONVIF") {
            HStack(spacing: 12) {
                Button {
                    model.scan()
                } label: {
                    Label(
                        model.cameras.isEmpty ? "Procurar câmeras" : "Procurar de novo",
                        systemImage: "antenna.radiowaves.left.and.right"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(StTool.camera.tone)
                .disabled(model.isScanning)

                if model.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }

                Spacer(minLength: 0)

                Text("\(model.cameras.count)")
                    .font(StFont.body(15, .bold))
                    .monospacedDigit()
                    .foregroundStyle(StTool.camera.tone)
                    .accessibilityLabel("\(model.cameras.count) câmeras encontradas")
            }
            .padding(.horizontal, 16)
        }
    }

    private var emptyState: some View {
        StCard(.tinted(.camera, strength: 0.10), padding: 18, spacing: 6) {
            Text("Nenhuma câmera na lista")
                .font(StFont.body(16, .bold))
                .foregroundStyle(Color.stTextPrimary)
            Text("Confira se a câmera está na mesma rede e se o ONVIF está ligado nela.")
                .font(StFont.body(13))
                .foregroundStyle(Color.stTextPrimary.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Lista

    private var cameraList: some View {
        VStack(spacing: 8) {
            ForEach(model.cameras) { camera in
                cameraRow(camera)
            }
        }
    }

    private func cameraRow(_ camera: ONVIFCamera) -> some View {
        let isSelected = camera.id == model.selectedID
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button {
            model.select(camera)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "video.fill")
                    .font(StFont.body(16, .semibold))
                    .foregroundStyle(StTool.camera.tone)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(StTool.camera.opacity(0.16)))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(camera.displayName)
                        .font(StFont.body(14.5, .semibold))
                        .foregroundStyle(Color.stTextPrimary)
                        .lineLimit(1)
                    Text("\(camera.host)\(camera.hardware.map { " · \($0)" } ?? "")")
                        .font(StFont.body(12))
                        .foregroundStyle(Color.stTextPrimary.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(StFont.body(16, .semibold))
                        .foregroundStyle(StTool.camera.tone)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(isSelected ? StTool.camera.opacity(0.12) : Color.stInk800))
            .overlay(shape.strokeBorder(isSelected ? StTool.camera.opacity(0.45) : .white.opacity(0.06), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(camera.displayName), \(camera.host)")
    }

    // MARK: Painel da câmera

    private func cameraPanel(_ camera: ONVIFCamera) -> some View {
        StCard(padding: 16, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(camera.displayName)
                        .font(StFont.body(16, .bold))
                        .foregroundStyle(Color.stTextPrimary)
                    Text(model.connection)
                        .font(StFont.body(12))
                        .foregroundStyle(model.isPTZReady ? StTool.timer.tone : Color.stTextPrimary.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if model.isConnecting {
                    ProgressView().controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                TextField("Usuário", text: Binding(
                    get: { model.username },
                    set: { model.username = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                SecureField("Senha", text: Binding(
                    get: { model.password },
                    set: { model.password = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                Button("Conectar") { model.reconnect() }
                    .buttonStyle(.bordered)
                    .tint(StTool.camera.tone)
                    .disabled(model.isConnecting)
            }

            StField("Velocidade", hint: "0% devagar · 100% rápido") {
                HStack(spacing: 12) {
                    Slider(value: Binding(
                        get: { model.speed },
                        set: { model.speed = $0 }
                    ), in: 0...100, step: 1)
                    .tint(StTool.camera.tone)
                    .labelsHidden()

                    Text("\(Int(model.speed.rounded()))%")
                        .font(StFont.body(15, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.stTextPrimary)
                        .frame(width: 62, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
            }

            ptzPad
        }
    }

    private var ptzPad: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("PTZ")
                    .font(StFont.body(13, .semibold))
                    .foregroundStyle(Color.stTextPrimary.opacity(0.78))
                Spacer()
                Button("Parar") { model.stop() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!model.isPTZReady)
            }

            PTZPad(
                isEnabled: model.isPTZReady,
                onBegin: { model.beginPad() },
                onChange: { model.updatePad($0) },
                onEnd: { model.endPad() }
            )

            Text("Arraste para pan e tilt · solte para parar")
                .font(StFont.body(12))
                .foregroundStyle(Color.stTextPrimary.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Hero

private struct CameraHero: View {
    let size: CGFloat
    let count: Int
    let isScanning: Bool
    let snapshot: NSImage?

    var body: some View {
        let side = min(size, 300)
        let shape = RoundedRectangle(cornerRadius: StRadius.card, style: .continuous)
        ZStack {
            shape.fill(StTool.camera.opacity(0.10))

            if let snapshot {
                Image(nsImage: snapshot)
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side * 0.72)
                    .clipShape(shape)
                    .overlay(alignment: .bottomLeading) {
                        Text("preview · 2 s")
                            .font(StFont.body(10, .semibold))
                            .foregroundStyle(Color.stTextPrimary.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.45), in: .capsule)
                            .padding(10)
                    }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "video.fill")
                        .font(.system(size: side * 0.20, weight: .semibold))
                        .foregroundStyle(StTool.camera.tone)
                        .shadow(color: StTool.camera.opacity(0.55), radius: 14)
                    Text("\(count)")
                        .font(StFont.body(side * 0.26, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.stTextPrimary)
                    Text(isScanning ? "procurando câmeras…" : count == 1 ? "câmera ONVIF" : "câmeras ONVIF")
                        .font(StFont.body(13, .semibold))
                        .foregroundStyle(Color.stTextPrimary.opacity(0.6))
                }
            }
        }
        .frame(width: side, height: side * 0.72)
        .overlay(shape.strokeBorder(StTool.camera.opacity(0.22), lineWidth: 1))
    }
}

// MARK: - Pad 2D

/// Joystick de PTZ: o deslocamento do ponto vira pan/tilt normalizados.
private struct PTZPad: View {
    let isEnabled: Bool
    let onBegin: () -> Void
    let onChange: (CGPoint) -> Void
    let onEnd: () -> Void

    @State private var knob = CGPoint.zero
    @State private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let radius = max(20, side / 2 - 18)
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)

            ZStack {
                Circle()
                    .fill(StTool.camera.opacity(0.06))
                Circle()
                    .strokeBorder(StTool.camera.opacity(0.25), lineWidth: 1)
                Circle()
                    .strokeBorder(StTool.camera.opacity(0.14), lineWidth: 1)
                    .padding(18)

                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 1, height: side - 46)
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: side - 46, height: 1)

                Circle()
                    .fill(StTool.camera.tone)
                    .frame(width: 30, height: 30)
                    .shadow(color: StTool.camera.opacity(0.55), radius: 9)
                    .offset(x: knob.x * radius, y: knob.y * radius)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            onBegin()
                        }
                        var x = (value.location.x - center.x) / radius
                        var y = (value.location.y - center.y) / radius
                        let length = hypot(x, y)
                        if length > 1 {
                            x /= length
                            y /= length
                        }
                        knob = CGPoint(x: x, y: y)
                        // No ONVIF, y positivo sobe.
                        onChange(CGPoint(x: x, y: -y))
                    }
                    .onEnded { _ in
                        isDragging = false
                        knob = .zero
                        onEnd()
                    }
            )
            .opacity(isEnabled ? 1 : 0.45)
            .allowsHitTesting(isEnabled)
        }
        .frame(height: 150)
    }
}

#endif
