//
//  WatchMotionPage.swift
//  SmartiumWatch
//
//  Página de sonda: mostra a atitude relativa do relógio como um joystick e a
//  posição integrada, para medir deriva no aparelho. Fica em Debug e Release:
//  o Watch do dia a dia é compilado em Release pelo Xcode.
//

import SwiftUI

struct WatchMotionPage: View {
    @State private var motion = StWatchMotion()
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private let accent = StTool.gimbal

    var body: some View {
        GeometryReader { proxy in
            let diameter = max(60, min(proxy.size.width - 28, proxy.size.height * 0.46))
            VStack(spacing: 3) {
                Text("SENSOR")
                    .font(StFont.body(10, .bold))
                    .tracking(1.4)
                    .foregroundStyle(accent.tone)
                dial(diameter: diameter)
                Text(angles)
                    .font(StFont.body(12, .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(status)
                    .font(StFont.body(9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(position)
                    .font(StFont.body(9))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                controls
            }
            .padding(.horizontal, 8)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .opacity(isLuminanceReduced ? 0.65 : 1)
        }
        .ignoresSafeArea()
        .containerBackground(for: .tabView) { Color.stInk900 }
        .onAppear { motion.start() }
        .onDisappear { motion.stop() }
    }

    // MARK: - Dial

    private func dial(diameter: CGFloat) -> some View {
        let radius = diameter / 2
        let relative = motion.relativeDegrees
        let dx = CGFloat(limit(relative.pan) / 30) * radius * 0.78
        let dy = CGFloat(-limit(relative.tilt) / 30) * radius * 0.78
        let active = motion.isRunning

        return ZStack {
            Circle()
                .stroke(accent.tint, lineWidth: 1)
            Circle()
                .stroke(accent.tint.opacity(0.55), lineWidth: 0.5)
                .frame(width: diameter * 0.66, height: diameter * 0.66)
            Rectangle()
                .fill(accent.tint.opacity(0.55))
                .frame(width: 0.5, height: diameter * 0.9)
            Rectangle()
                .fill(accent.tint.opacity(0.55))
                .frame(width: diameter * 0.9, height: 0.5)
            Circle()
                .fill(active ? accent.tone : Color.gray.opacity(0.5))
                .frame(width: 9, height: 9)
                .shadow(color: active ? accent.tone.opacity(0.8) : .clear, radius: 4)
                .offset(x: dx, y: dy)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Atitude relativa")
        .accessibilityValue("Pan \(angle(relative.pan)) graus, tilt \(angle(relative.tilt)) graus")
    }

    // MARK: - Text

    private var angles: String {
        let value = motion.relativeDegrees
        return "PAN \(angle(value.pan))°  TILT \(angle(value.tilt))°"
    }

    private var status: String {
        switch motion.phase {
        case .running:
            let hz = Int(motion.sampleRate.rounded())
            return "\(hz) Hz · \(motion.frameName)"
        case .idle:
            return "parado"
        case .unavailable:
            return "Core Motion indisponível"
        case .denied:
            return "permissão negada"
        case .failed(let message):
            return message
        }
    }

    private var position: String {
        let meters = motion.positionMeters.formatted(.number.precision(.fractionLength(2)))
        let seconds = Int(motion.zeroedFor.rounded())
        return "inercial \(meters) m · \(seconds) s"
    }

    private func angle(_ value: Double) -> String {
        let text = abs(value).formatted(.number.precision(.fractionLength(1)))
        return (value < 0 ? "−" : "+") + text
    }

    private func limit(_ value: Double) -> Double {
        min(max(value, -30), 30)
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        switch motion.phase {
        case .running:
            Button("Zerar") { motion.zero() }
                .buttonStyle(.borderedProminent)
                .tint(accent.tone)
                .controlSize(.mini)
        case .idle:
            Button("Iniciar") { motion.start() }
                .buttonStyle(.borderedProminent)
                .tint(accent.tone)
                .controlSize(.mini)
        case .unavailable, .denied, .failed:
            Button("Tentar") { motion.start() }
                .buttonStyle(.bordered)
                .tint(accent.tone)
                .controlSize(.mini)
        }
    }
}
