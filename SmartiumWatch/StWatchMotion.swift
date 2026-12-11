//
//  StWatchMotion.swift
//  SmartiumWatch
//
//  Sonda inercial do Apple Watch (v0.14). Só no watchOS.
//
//  O que o Watch entrega de verdade:
//  - atitude fundida (quaternion) a partir de acelerômetro + giroscópio, com
//    Z vertical dado pela gravidade (referência arbitrária no plano horizontal);
//  - aceleração do usuário sem gravidade, que integrada duas vezes dá uma
//    posição que deriva em segundos (é o teste que esta sonda mostra);
//  - taxa de rotação do giroscópio.
//
//  A atitude é o sinal útil para o gimbal; a posição é só evidência da deriva.
//

import CoreMotion
import Foundation
import simd
import Observation

@Observable
final class StWatchMotion {
    enum Phase: Equatable, Sendable {
        case idle
        case running
        case unavailable
        case denied
        case failed(String)
    }

    /// Ângulos em radianos, como o Core Motion entrega.
    nonisolated struct Euler: Sendable, Equatable {
        var yaw = 0.0
        var pitch = 0.0
        var roll = 0.0

        static let zero = Euler()

        var degrees: (yaw: Double, pitch: Double, roll: Double) {
            (yaw * 180 / .pi, pitch * 180 / .pi, roll * 180 / .pi)
        }
    }

    /// Uma amostra copiada para fora da fila do Core Motion.
    nonisolated struct Sample: Sendable {
        let timestamp: TimeInterval
        let quaternion: SIMD4<Double>
        let gravity: SIMD3<Double>
        let userAcceleration: SIMD3<Double>
        let rotationRate: SIMD3<Double>

        init(_ motion: CMDeviceMotion) {
            timestamp = motion.timestamp
            let q = motion.attitude.quaternion
            quaternion = SIMD4(q.x, q.y, q.z, q.w)
            gravity = SIMD3(motion.gravity.x, motion.gravity.y, motion.gravity.z)
            userAcceleration = SIMD3(
                motion.userAcceleration.x,
                motion.userAcceleration.y,
                motion.userAcceleration.z
            )
            rotationRate = SIMD3(
                motion.rotationRate.x,
                motion.rotationRate.y,
                motion.rotationRate.z
            )
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var sampleRate = 0.0
    /// Atitude absoluta na referência escolhida.
    private(set) var absolute = Euler.zero
    /// Atitude relativa ao último `zero()`, que é o que interessa para controlar.
    private(set) var relative = Euler.zero
    /// Posição integrada duas vezes (metros). Deriva: é o ponto da sonda.
    private(set) var position = SIMD3<Double>()
    private(set) var speed = 0.0
    private(set) var frameName = "—"
    private(set) var availableFrames = "—"
    private(set) var authorization: CMAuthorizationStatus = .notDetermined
    private(set) var zeroedAt: Date?

    var isRunning: Bool { phase == .running }

    var relativeDegrees: (pan: Double, tilt: Double, roll: Double) {
        let value = relative.degrees
        return (value.yaw, value.pitch, value.roll)
    }

    var absoluteDegrees: (yaw: Double, pitch: Double, roll: Double) { absolute.degrees }
    var positionMeters: Double { simd_length(position) }

    var zeroedFor: TimeInterval {
        guard let zeroedAt else { return 0 }
        return Date().timeIntervalSince(zeroedAt)
    }

    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue
    @ObservationIgnored private var reference: SIMD4<Double>?
    @ObservationIgnored private var latestQuaternion: SIMD4<Double>?
    @ObservationIgnored private var velocity = SIMD3<Double>()
    @ObservationIgnored private var lastTimestamp: TimeInterval?
    @ObservationIgnored private var lastIntegrationTimestamp: TimeInterval?

    init() {
        let queue = OperationQueue()
        queue.name = "dev.smartium.watch.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        self.queue = queue
    }

    /// Começa a ler o movimento. `corrected` usa a bússola para corrigir yaw;
    /// perto do metal do gimbal, a versão sem bússola costuma ser mais estável.
    func start(corrected: Bool = false) {
        guard !manager.isDeviceMotionActive else {
            phase = .running
            return
        }

        authorization = CMMotionManager.authorizationStatus
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        availableFrames = Self.names(of: frames)

        guard manager.isDeviceMotionAvailable else {
            phase = .unavailable
            return
        }
        guard authorization != .denied, authorization != .restricted else {
            phase = .denied
            return
        }

        let frame: CMAttitudeReferenceFrame
        if corrected, frames.contains(.xArbitraryCorrectedZVertical) {
            frame = .xArbitraryCorrectedZVertical
        } else if frames.contains(.xArbitraryZVertical) {
            frame = .xArbitraryZVertical
        } else if frames.contains(.xArbitraryCorrectedZVertical) {
            frame = .xArbitraryCorrectedZVertical
        } else {
            phase = .unavailable
            return
        }

        manager.deviceMotionUpdateInterval = 1.0 / 50.0
        manager.showsDeviceMovementDisplay = false
        frameName = Self.name(of: frame)
        sampleRate = 0
        lastTimestamp = nil
        lastIntegrationTimestamp = nil
        phase = .running

        manager.startDeviceMotionUpdates(using: frame, to: queue) { [weak self] motion, error in
            if let error {
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.fail(message)
                }
                return
            }
            guard let motion else { return }
            let sample = Sample(motion)
            Task { @MainActor [weak self] in
                self?.ingest(sample)
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        phase = .idle
        sampleRate = 0
        lastTimestamp = nil
        lastIntegrationTimestamp = nil
    }

    /// Marca a atitude atual como neutra e zera a posição inercial.
    func zero() {
        guard let latestQuaternion else { return }
        reference = latestQuaternion
        relative = .zero
        position = .zero
        velocity = .zero
        speed = 0
        lastIntegrationTimestamp = nil
        zeroedAt = Date()
    }

    private func fail(_ message: String) {
        manager.stopDeviceMotionUpdates()
        phase = .failed(message)
        sampleRate = 0
    }

    private func ingest(_ sample: Sample) {
        guard phase == .running else { return }

        if let last = lastTimestamp, sample.timestamp > last {
            let hz = 1 / (sample.timestamp - last)
            sampleRate = sampleRate == 0 ? hz : sampleRate * 0.9 + hz * 0.1
        }
        lastTimestamp = sample.timestamp
        latestQuaternion = sample.quaternion
        absolute = Self.euler(from: sample.quaternion)

        // A primeira amostra vira o neutro: a página abre com o joystick zerado.
        if reference == nil {
            reference = sample.quaternion
            velocity = .zero
            position = .zero
            lastIntegrationTimestamp = nil
            zeroedAt = Date()
        }

        guard let reference else { return }

        let delta = Self.multiply(sample.quaternion, Self.conjugate(reference))
        relative = Self.euler(from: delta)

        if let last = lastIntegrationTimestamp, sample.timestamp > last {
            // Integração crua, sem ZUPT nem filtro: é para ver a deriva.
            let dt = min(max(sample.timestamp - last, 0), 0.1)
            let acceleration = Self.rotate(sample.userAcceleration * 9.80665, by: sample.quaternion)
            velocity += acceleration * dt
            position += velocity * dt
            speed = simd_length(velocity)
        }
        lastIntegrationTimestamp = sample.timestamp
    }

    // MARK: - Quaternion math (nonisolated, safe off the main actor)

    nonisolated static func conjugate(_ q: SIMD4<Double>) -> SIMD4<Double> {
        SIMD4(-q.x, -q.y, -q.z, q.w)
    }

    /// Hamilton product: `a * b`.
    nonisolated static func multiply(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> SIMD4<Double> {
        let av = SIMD3(a.x, a.y, a.z)
        let bv = SIMD3(b.x, b.y, b.z)
        let w = a.w * b.w - simd_dot(av, bv)
        let v = a.w * bv + b.w * av + simd_cross(av, bv)
        return SIMD4(v.x, v.y, v.z, w)
    }

    /// Rotaciona `v` (frame do corpo) para a referência.
    nonisolated static func rotate(_ v: SIMD3<Double>, by q: SIMD4<Double>) -> SIMD3<Double> {
        let u = SIMD3(q.x, q.y, q.z)
        let t = 2 * simd_cross(u, v)
        return v + q.w * t + simd_cross(u, t)
    }

    /// Yaw/pitch/roll no eixo ZYX (yaw em Z, pitch em Y, roll em X).
    nonisolated static func euler(from q: SIMD4<Double>) -> Euler {
        let x = q.x, y = q.y, z = q.z, w = q.w
        let sinPitch = 2 * (w * y - z * x)
        let pitch = asin(min(max(sinPitch, -1), 1))
        let roll = atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y))
        let yaw = atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z))
        return Euler(yaw: yaw, pitch: pitch, roll: roll)
    }

    nonisolated static func name(of frame: CMAttitudeReferenceFrame) -> String {
        if frame == .xArbitraryZVertical { return "Z vertical" }
        if frame == .xArbitraryCorrectedZVertical { return "Z vertical + bússola" }
        if frame == .xMagneticNorthZVertical { return "norte magnético" }
        if frame == .xTrueNorthZVertical { return "norte verdadeiro" }
        return "—"
    }

    nonisolated static func names(of frames: CMAttitudeReferenceFrame) -> String {
        let names = [
            frames.contains(.xArbitraryZVertical) ? "Z vertical" : nil,
            frames.contains(.xArbitraryCorrectedZVertical) ? "Z+bússola" : nil,
            frames.contains(.xMagneticNorthZVertical) ? "N magnético" : nil,
            frames.contains(.xTrueNorthZVertical) ? "N verdadeiro" : nil,
        ].compactMap { $0 }
        return names.isEmpty ? "nenhuma" : names.joined(separator: ", ")
    }
}
