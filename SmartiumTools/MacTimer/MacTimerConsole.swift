//
//  MacTimerConsole.swift
//  SmartiumTools
//
//  Console de produção do timer no Mac (⌥⌘K). Escondida de propósito:
//  só abre pelo atalho, muda o restante em silêncio e some. Existe para o
//  ajuste discreto que o produtor pede no palco — nada de botão na tela.
//

#if SMARTIUM_APP && os(macOS)

import SwiftUI

struct MacTimerConsole: View {
    @Environment(\.dismiss) private var dismiss
    @State private var service = StMacTimerService.shared
    @State private var targetText = ""
    @State private var note: String?

    private let steps: [(label: String, delta: TimeInterval)] = [
        ("−5 min", -300), ("−1 min", -60), ("−10 s", -10),
        ("+10 s", 10), ("+1 min", 60), ("+5 min", 300)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            readout

            if service.isActive {
                quickSteps
                setRow
                if let note {
                    Text(note)
                        .font(StFont.body(12, .medium))
                        .foregroundStyle(StTool.timer.tone)
                }
            } else {
                Text("Timer parado — inicie um timer para usar o console.")
                    .font(StFont.body(13))
                    .foregroundStyle(Color.stTextSecondary)
            }

            Divider().overlay(Color.stTextPrimary.opacity(0.08))

            Text("⌥⌘K abre e fecha · só produção")
                .font(StFont.body(11, .medium))
                .foregroundStyle(Color.stTextPrimary.opacity(0.35))
        }
        .padding(20)
        .frame(width: 430)
        .background(Color.stInk900)
        .preferredColorScheme(.dark)
        .onAppear {
            targetText = Self.format(service.remaining ?? 0)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(StFont.body(14, .semibold))
                .foregroundStyle(StTool.timer.tone)
            Text("Console")
                .font(StFont.body(17, .bold))
                .foregroundStyle(Color.stTextPrimary)
            Spacer()
            Text("produção")
                .font(StFont.body(11, .semibold))
                .tracking(1)
                .foregroundStyle(Color.stTextSecondary)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(StFont.body(12, .bold))
                    .foregroundStyle(Color.stTextSecondary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.stInk600))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fechar console")
        }
    }

    private var readout: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("RESTANTE")
                .font(StFont.body(11, .semibold))
                .tracking(1.2)
                .foregroundStyle(Color.stTextSecondary)
            Spacer()
            Text(Self.format(service.remaining ?? 0))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.stTextPrimary)
        }
        .padding(.top, 2)
    }

    private var quickSteps: some View {
        HStack(spacing: 6) {
            ForEach(steps, id: \.label) { step in
                Button(step.label) {
                    let expected = max(0, (service.remaining ?? 0) + step.delta)
                    service.adjust(by: step.delta)
                    targetText = Self.format(expected)
                    note = "restante = \(Self.format(expected))"
                }
                .buttonStyle(.plain)
                .font(StFont.body(12, .semibold))
                .foregroundStyle(Color.stTextPrimary)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.stInk700)
                )
            }
        }
        .disabled(!service.isActive)
    }

    private var setRow: some View {
        HStack(spacing: 8) {
            TextField("mm:ss", text: $targetText)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.stTextPrimary)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.stInk800)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.stTextPrimary.opacity(0.10), lineWidth: 1)
                        )
                )
                .onSubmit(apply)

            Button("Aplicar", action: apply)
                .buttonStyle(.plain)
                .font(StFont.body(12, .bold))
                .foregroundStyle(StTool.timer.tone)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(StTool.timer.opacity(0.16))
                )
        }
        .disabled(!service.isActive)
    }

    private func apply() {
        guard let seconds = Self.parse(targetText), seconds > 0 else {
            note = "formato: mm:ss ou hh:mm:ss"
            return
        }
        service.setRemaining(seconds)
        targetText = Self.format(service.remaining ?? 0)
        note = "restante = \(targetText)"
    }

    // MARK: Format

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3_600, m = (total % 3_600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }

    static func parse(_ text: String) -> TimeInterval? {
        let parts = text
            .trimmingCharacters(in: .whitespaces)
            .split(separator: ":")
            .compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        let seconds = parts.reversed().enumerated().reduce(0) { total, item in
            total + item.element * Int(pow(60.0, Double(item.offset)))
        }
        return TimeInterval(seconds)
    }
}
#endif
