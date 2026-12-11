//
//  GimbalView.swift
//  SmartiumTools
//
//  Tela Desautomação: controle manual do gimbal SLF-10 (BLE, protocolo M07)
//  pelo Mac. O iPhone fica preso no gimbal e não é operado à mão; por isso a
//  tela é só do macOS. Pad 2D de Pan (yaw) e Tilt (pitch), com trava de posição.
//

#if SMARTIUM_APP && os(macOS)

import CoreBluetooth
import Observation
import SwiftUI

// MARK: - Protocolo

/// Um status `84 0B 01` do gimbal, em décimos de grau.
nonisolated struct GimbalAngles: Sendable {
    var pitch: Int16
    var roll: Int16
    var yaw: Int16
    var state: UInt8
}

nonisolated enum GimbalConnectionPhase: Equatable, Sendable {
    case searching
    case connected
    case unavailable
}

/// Fala com o serviço FFE0 do gimbal: escreve comandos no FFE1 e escuta o
/// status no FFE2. O frame de comando é
/// `48 0D 02 [speed][pitch][roll][yaw][mode] checksum`, ângulos em 0,1°.
final class GimbalLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onAngles: ((GimbalAngles) -> Void)?
    var onPhase: ((GimbalConnectionPhase) -> Void)?

    @ObservationIgnored private let serviceUUID = CBUUID(string: "FFE0")
    @ObservationIgnored private let writeUUID = CBUUID(string: "FFE1")
    @ObservationIgnored private let notifyUUID = CBUUID(string: "FFE2")

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var scanTimeout: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func stop() {
        scanTimeout?.cancel()
        scanTimeout = nil
        retryTask?.cancel()
        retryTask = nil
        if let central, let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        central?.stopScan()
        central = nil
        peripheral = nil
        writeCharacteristic = nil
    }

    func send(_ data: Data) {
        guard let peripheral, let writeCharacteristic else { return }
        peripheral.writeValue(data, for: writeCharacteristic, type: .withResponse)
    }

    // MARK: Central

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            onPhase?(.unavailable)
            return
        }
        discover()
    }

    private func discover() {
        guard let central else { return }
        retryTask?.cancel()
        retryTask = nil
        onPhase?(.searching)
        if let connected = pick(central.retrieveConnectedPeripherals(withServices: [serviceUUID])) {
            connect(connected)
            return
        }
        central.scanForPeripherals(withServices: [serviceUUID], options: nil)
        scanTimeout?.cancel()
        scanTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.peripheral == nil else { return }
            self.central?.stopScan()
            let visible = self.central?.retrieveConnectedPeripherals(withServices: [self.serviceUUID]) ?? []
            if let connected = self.pick(visible) {
                self.connect(connected)
            } else {
                self.onPhase?(.unavailable)
                self.scheduleRetry()
            }
        }
    }

    /// Se o gimbal for ligado depois do app, continua tentando sozinho.
    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled,
                  self.central?.state == .poweredOn,
                  self.peripheral == nil else { return }
            self.discover()
        }
    }

    private func pick(_ peripherals: [CBPeripheral]) -> CBPeripheral? {
        peripherals.first { ($0.name ?? "").contains("SLF") } ?? peripherals.first
    }

    private func connect(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        central?.connect(peripheral, options: nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard self.peripheral == nil else { return }
        retryTask?.cancel()
        retryTask = nil
        central.stopScan()
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        onPhase?(.unavailable)
        scheduleRetry()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        self.peripheral = nil
        writeCharacteristic = nil
        onPhase?(.searching)
        discover()
    }

    // MARK: Peripheral

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            onPhase?(.unavailable)
            scheduleRetry()
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        var notifyCharacteristic: CBCharacteristic?
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == writeUUID { writeCharacteristic = characteristic }
            if characteristic.uuid == notifyUUID { notifyCharacteristic = characteristic }
        }
        if let notifyCharacteristic {
            peripheral.setNotifyValue(true, for: notifyCharacteristic)
        }
        if writeCharacteristic != nil {
            onPhase?(.connected)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value, let angles = Self.parse(data) else { return }
        onAngles?(angles)
    }

    static func parse(_ data: Data) -> GimbalAngles? {
        let bytes = [UInt8](data)
        guard bytes.count >= 11, bytes[0] == 0x84, bytes[2] == 0x01 else { return nil }
        func int16(_ index: Int) -> Int16 {
            Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)
        }
        return GimbalAngles(pitch: int16(3), roll: int16(5), yaw: int16(7), state: bytes[9])
    }
}

// MARK: - Modelo

@Observable
final class GimbalModel {
    /// One controller for the whole app run: leaving the tab keeps the
    /// gimbal connected and holding the last position.
    static let shared = GimbalModel()

    /// Alvo do slider de Pan, em graus (-180...180).
    var pan: Double = 0 {
        didSet { sendIfNeeded() }
    }
    /// Alvo do slider de Tilt, em graus (-90...90).
    var tilt: Double = 0 {
        didSet { sendIfNeeded() }
    }
    /// Velocidade do movimento, 0...100%.
    var speedPercent: Double = 100 {
        didSet { sendIfNeeded() }
    }
    /// Modo leitura: só escuta o status (FFE2) e não escreve nada no FFE1,
    /// deixando os controles físicos do gimbal livres.
    var isReadOnly = false {
        didSet {
            guard oldValue != isReadOnly, !isReadOnly else { return }
            send()
        }
    }

    private(set) var livePan: Double = 0
    private(set) var liveTilt: Double = 0
    private(set) var liveRoll: Double = 0
    private(set) var motionState: UInt8 = 0
    private(set) var phase: GimbalConnectionPhase = .searching

    @ObservationIgnored private let link = GimbalLink()
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var isAdopting = false
    @ObservationIgnored private var hasAdopted = false
    @ObservationIgnored private var pendingONVIF: (pan: Double, tilt: Double, speed: Double)?

    /// Velocidade máxima do firmware (0,1°/s); 4000 ≈ 15°/s na prática.
    private static let maxSpeed = 4000.0
    private static let holdMode: UInt8 = 1

    private init() {
        link.onPhase = { [weak self] phase in
            guard let self else { return }
            self.phase = phase
            if phase != .connected {
                self.hasAdopted = false
            }
        }
        link.onAngles = { [weak self] angles in
            self?.apply(angles)
        }
    }

    func start() {
        guard heartbeat == nil else { return }
        link.start()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                self?.send()
            }
        }
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        link.stop()
    }

    /// true depois que o primeiro status do gimbal chegou.
    var isPositionAdopted: Bool { hasAdopted }

    /// Botão "Procurar de novo": reinicia a conexão BLE do zero.
    func refresh() {
        link.stop()
        hasAdopted = false
        phase = .searching
        link.start()
    }

    /// `state` do frame de status, em texto.
    var motionStateLabel: String {
        switch motionState {
        case 0: "parado"
        case 1: "em movimento"
        case 2: "no alvo"
        default: "estado \(motionState)"
        }
    }

    var subtitle: String {
        switch phase {
        case .searching: "Procurando gimbal…"
        case .connected: "Conectado • SLF-10"
        case .unavailable: "Gimbal não encontrado"
        }
    }

    var headerStatus: StHeaderStatus {
        phase == .connected ? .active : .ready
    }

    private func apply(_ angles: GimbalAngles) {
        let panDegrees = Self.normalized(Double(angles.yaw) / 10)
        let tiltDegrees = Double(angles.pitch) / 10
        livePan = panDegrees
        liveTilt = tiltDegrees
        liveRoll = Double(angles.roll) / 10
        motionState = angles.state
        guard !hasAdopted else { return }
        hasAdopted = true
        isAdopting = true
        pan = panDegrees
        tilt = tiltDegrees
        isAdopting = false

        // Se o ONVIF mandou algo antes do gimbal aparecer, aplica agora.
        if let pending = pendingONVIF {
            pendingONVIF = nil
            applyONVIF(pan: pending.pan, tilt: pending.tilt, speed: pending.speed)
        }
    }

    private func sendIfNeeded() {
        guard !isAdopting, hasAdopted else { return }
        send()
    }

    /// Entrada ONVIF: pan/tilt em graus e velocidade 0...100. O gimbal usa
    /// posição absoluta com trava, então cada comando é um alvo.
    func applyONVIF(pan: Double, tilt: Double, speed: Double) {
        pendingONVIF = (pan, tilt, speed)
        isAdopting = true
        self.pan = min(180, max(-180, pan))
        self.tilt = min(90, max(-90, tilt))
        speedPercent = min(100, max(0, speed))
        isAdopting = false
        send()
    }

    /// Stop do ONVIF: segura onde está e zera a velocidade.
    func stopONVIF() {
        isAdopting = true
        pan = livePan
        tilt = liveTilt
        speedPercent = 0
        isAdopting = false
        send()
    }

    private func send() {
        guard phase == .connected, hasAdopted, !isReadOnly else { return }
        let speed = Int16((speedPercent / 100 * Self.maxSpeed).rounded())
        link.send(Self.command(speed: speed, pitch: tilt, roll: 0, yaw: pan, mode: Self.holdMode))
    }

    /// Monta o frame de comando. O yaw vai em 0...360 para não depender de
    /// ângulo negativo no firmware.
    static func command(speed: Int16, pitch: Double, roll: Double, yaw: Double, mode: UInt8) -> Data {
        let yawDegrees = yaw.truncatingRemainder(dividingBy: 360)
        let yawUnits = Int16(((yawDegrees < 0 ? yawDegrees + 360 : yawDegrees) * 10).rounded())
        let pitchUnits = Int16((pitch * 10).rounded())
        let rollUnits = Int16((roll * 10).rounded())

        var payload = Data()
        for value in [speed, pitchUnits, rollUnits, yawUnits] {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { payload.append(contentsOf: $0) }
        }
        payload.append(mode)

        var frame = Data([0x48, 0x0D, 0x02])
        frame.append(payload)
        var checksum: UInt8 = 0
        for byte in frame.dropFirst() { checksum ^= byte }
        checksum = checksum &+ payload[0]
        frame.append(checksum)
        return frame
    }

    static func normalized(_ degrees: Double) -> Double {
        var value = degrees.truncatingRemainder(dividingBy: 360)
        if value > 180 { value -= 360 }
        if value < -180 { value += 360 }
        return value
    }
}

// MARK: - Tela

/// Tela Desautomação: o operador comanda o gimbal à mão, sem presets automáticos.
struct GimbalView: View {
    private var model = GimbalModel.shared
    private var onvif = ONVIFBridgeModel.shared
    @AppStorage("st.gimbal.readOnly") private var isReadOnly = false

    var body: some View {
        @Bindable var model = model
        StAdaptiveToolLayout(tool: .gimbal, tag: "Desautomação") { size in
            GimbalHero(
                size: size,
                pan: model.livePan,
                tilt: model.liveTilt,
                isConnected: model.phase == .connected
            )
        } controls: {
            StToolHeader(
                title: "Desautomação",
                subtitle: model.subtitle,
                tool: .gimbal,
                status: model.headerStatus
            )
            HStack {
                Spacer(minLength: 0)
                Button {
                    model.refresh()
                } label: {
                    Label("Procurar de novo", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.phase == .searching)
            }
            GimbalPositionField(
                pan: $model.pan,
                tilt: $model.tilt,
                isEnabled: model.phase == .connected && !isReadOnly,
                hint: isReadOnly ? "Modo leitura: os controles físicos do gimbal mandam" : "Arraste para pan e tilt"
            )
            onvifCard
            StField("Modo leitura", hint: "Só observa o gimbal; não manda comando nem trava a posição") {
                HStack(spacing: 12) {
                    Toggle("Somente leitura", isOn: $isReadOnly)
                        .toggleStyle(.switch)
                        .tint(StTool.gimbal.tone)
                    Spacer(minLength: 0)
                    if isReadOnly {
                        Text("PAN \(model.livePan, format: .number.precision(.fractionLength(1)))° · TILT \(model.liveTilt, format: .number.precision(.fractionLength(1)))° · ROLL \(model.liveRoll, format: .number.precision(.fractionLength(1)))°")
                            .font(StFont.body(12.5, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(StTool.gimbal.tone)
                    }
                }
                .padding(.horizontal, 16)
            }
            StField("Sensibilidade", hint: "0% devagar · 100% rápido") {
                HStack(spacing: 12) {
                    Slider(value: $model.speedPercent, in: 0...100, step: 1)
                        .tint(StTool.gimbal.tone)
                        .labelsHidden()
                    Text("\(Int(model.speedPercent.rounded()))%")
                        .font(StFont.body(15, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.stTextPrimary)
                        .frame(width: 62, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
            }
        }
        .task {
            model.isReadOnly = isReadOnly
            model.start()
        }
        .onChange(of: isReadOnly) { _, newValue in
            model.isReadOnly = newValue
        }
    }
}

// MARK: - ONVIF (entrada do gimbal)

extension GimbalView {
    /// ONVIF/VISCA não são ferramentas: são entradas a mais para este gimbal.
    var onvifCard: some View {
        StCard(.tinted(.gimbal, strength: 0.09), padding: 14, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(StFont.body(16, .semibold))
                    .foregroundStyle(StTool.gimbal.tone)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(StTool.gimbal.opacity(0.16)))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("PTZ de rede")
                        .font(StFont.body(14, .bold))
                        .foregroundStyle(Color.stTextPrimary)
                    Text(onvif.isRunning ? "ONVIF e VISCA · pan, tilt e velocidade" : "Servidores parados")
                        .font(StFont.body(11))
                        .foregroundStyle(Color.stTextPrimary.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Toggle("PTZ de rede", isOn: Binding(
                    get: { onvif.isRunning || onvif.isStarting },
                    set: { $0 ? onvif.start() : onvif.stop() }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(StTool.gimbal.tone)
            }

            protocolLine(
                "ONVIF",
                onvif.address.isEmpty
                    ? "http://\(localIPv4() ?? "localhost"):8080/onvif/device_service"
                    : onvif.address,
                running: onvif.onvifRunning
            )
            protocolLine(
                "VISCA",
                onvif.viscaAddress.isEmpty
                    ? "\(localIPv4() ?? "localhost"):52381"
                    : onvif.viscaAddress,
                running: onvif.viscaRunning
            )

            if let error = onvif.error {
                Text(error)
                    .font(StFont.body(11))
                    .foregroundStyle(StTool.voice.tone)
                    .lineLimit(2)
            }
            if let error = onvif.viscaError {
                Text(error)
                    .font(StFont.body(11))
                    .foregroundStyle(StTool.voice.tone)
                    .lineLimit(2)
            }

            if onvif.lastAt != nil {
                HStack(spacing: 18) {
                    onvifValue("PAN", String(format: "%.1f°", onvif.panDegrees))
                    onvifValue("TILT", String(format: "%.1f°", onvif.tiltDegrees))
                    onvifValue("VEL.", "\(Int(onvif.speedPercent.rounded()))%")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func protocolLine(_ name: String, _ value: String, running: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(running ? StTool.timer.tone : Color.stTextPrimary.opacity(0.25))
                .frame(width: 6, height: 6)
            Text(name)
                .font(StFont.body(9, .bold))
                .tracking(0.6)
                .foregroundStyle(Color.stTextPrimary.opacity(0.5))
                .frame(width: 42, alignment: .leading)
            Text(value)
                .font(StFont.code(10))
                .foregroundStyle(running ? StTool.gimbal.tone : Color.stTextPrimary.opacity(0.5))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private func onvifValue(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(StFont.body(9, .bold))
                .tracking(0.7)
                .foregroundStyle(Color.stTextPrimary.opacity(0.45))
            Text(value)
                .font(StFont.code(13))
                .foregroundStyle(Color.stTextPrimary)
                .monospacedDigit()
        }
    }
}

// MARK: - Pad 2D

/// Posição num plano 16:9: X = pan (-180...180), Y = tilt (90 no topo).
private struct GimbalPositionField: View {
    @Binding var pan: Double
    @Binding var tilt: Double
    var isEnabled: Bool
    var hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Posição")
                .font(StFont.body(13, .semibold))
                .foregroundStyle(Color.stTextPrimary.opacity(0.78))
                .padding(.leading, 4)

            GimbalPad(pan: $pan, tilt: $tilt)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .opacity(isEnabled ? 1 : 0.55)
                .allowsHitTesting(isEnabled)

            Text(hint)
                .font(StFont.body(12.5))
                .foregroundStyle(Color.stTextPrimary.opacity(0.55))
                .padding(.leading, 4)
        }
    }
}

private struct GimbalPad: View {
    @Binding var pan: Double
    @Binding var tilt: Double

    private let knob: CGFloat = 38

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let inset = knob / 2
            let usableWidth = max(size.width - knob, 1)
            let usableHeight = max(size.height - knob, 1)
            let x = inset + CGFloat((pan + 180) / 360) * usableWidth
            let y = inset + CGFloat((90 - tilt) / 180) * usableHeight

            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(StFieldColor.fill.color)

                Path { path in
                    path.move(to: CGPoint(x: size.width / 2, y: 0))
                    path.addLine(to: CGPoint(x: size.width / 2, y: size.height))
                    path.move(to: CGPoint(x: 0, y: size.height / 2))
                    path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                }
                .stroke(Color.stTextPrimary.opacity(0.16), lineWidth: 1)

                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.stTextPrimary.opacity(0.78))
                    .frame(width: knob, height: knob)
                    .position(x: x, y: y)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let px = min(max(value.location.x - inset, 0), usableWidth)
                        let py = min(max(value.location.y - inset, 0), usableHeight)
                        pan = Double(px / usableWidth) * 360 - 180
                        tilt = 90 - Double(py / usableHeight) * 180
                    }
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.stTextPrimary.opacity(0.18), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct GimbalHero: View {
    let size: CGFloat
    let pan: Double
    let tilt: Double
    let isConnected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(StTool.gimbal.opacity(0.10))
                .frame(width: size * 0.94, height: size * 0.94)
            Circle()
                .strokeBorder(StTool.gimbal.opacity(0.30), lineWidth: 1)
                .frame(width: size * 0.94, height: size * 0.94)
            VStack(spacing: size * 0.03) {
                Image(systemName: "gyroscope")
                    .font(.system(size: size * 0.20, weight: .semibold))
                    .foregroundStyle(StTool.gimbal.tone)
                    .shadow(color: StTool.gimbal.opacity(0.55), radius: 13)
                    .accessibilityHidden(true)
                HStack(alignment: .top, spacing: size * 0.10) {
                    metric("PAN", pan)
                    metric("TILT", tilt)
                }
            }
        }
        .frame(width: size, height: size)
        .opacity(isConnected ? 1 : 0.55)
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: String, _ value: Double) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(StFont.body(12, .semibold))
                .foregroundStyle(Color.stTextPrimary.opacity(0.55))
            StBigNumber(String(format: "%.1f", value), unit: "°", size: 34)
        }
    }
}

#endif
