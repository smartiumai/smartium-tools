//
//  StBuildSplash.swift
//  SmartiumTools
//
//  Splash de desenvolvimento: mostra commit, data/hora da build e versão ao
//  abrir o app. Compila no app e no Watch; aparece em Debug e nas builds
//  locais de Release (SMARTIUM_BUILD_SPLASH).
//

import SwiftUI

/// Dados da build exibidos pelo splash. Cada target gera o seu
/// (`StBuildInfo.generated.swift`) e passa por parâmetro.
nonisolated struct StBuildIdentity: Sendable {
    let commit: String
    let commitSubject: String
    let branch: String
    let isDirty: Bool
    let buildDate: Date
    let version: String
    let buildNumber: String
    let configuration: String
}

/// Identidade da build em tela cheia, com toque (ou alguns segundos) para sair.
struct StBuildSplash: View {
    let identity: StBuildIdentity
    var onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.stInkBase
                .ignoresSafeArea()

            RadialGradient(
                colors: [StTool.form.glow, .clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: Self.glowRadius
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [StTool.gimbal.glow, .clear],
                center: .bottomTrailing,
                startRadius: 10,
                endRadius: Self.glowRadius
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                content
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(accessibilityText)
    }

    // MARK: - Conteúdo

    private var content: some View {
        VStack(alignment: .leading, spacing: Self.stackSpacing) {
            Text(badgeText)
                .font(StFont.body(Self.badgeSize, .bold))
                .tracking(1.1)
                .foregroundStyle(StTool.form.light)
                .padding(.horizontal, Self.badgeHorizontalPadding)
                .padding(.vertical, Self.badgeVerticalPadding)
                .background(StTool.form.tint, in: .capsule)
                .overlay {
                    Capsule().strokeBorder(StTool.form.opacity(0.35), lineWidth: 1)
                }

            Text("Smartium\(Text("Tools").foregroundStyle(StTool.form.tone))")
                .font(.stLogo(size: Self.logoSize))
                .foregroundStyle(Color.stTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            VStack(alignment: .leading, spacing: 4) {
                #if os(watchOS)
                // Commit e branch numa linha só: sobra espaço para o OK.
                HStack(spacing: 5) {
                    Text(identity.commit)
                        .foregroundStyle(Color.stTextPrimary)
                    Text("\(identity.branch)\(identity.isDirty ? "*" : "")")
                        .foregroundStyle(identity.isDirty ? StTool.fx.tone : Color.stTextSecondary)
                }
                .font(StFont.code(Self.hashSize))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                #else
                Text(identity.commit)
                    .font(StFont.code(Self.hashSize))
                    .foregroundStyle(Color.stTextPrimary)
                #endif

                Text(identity.commitSubject)
                    .font(StFont.body(Self.subjectSize))
                    .foregroundStyle(Color.stTextSecondary)
                    .lineLimit(Self.subjectLines)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.vertical, Self.dividerPadding)

            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                row("Build", dateText)
                row("Versão", "\(identity.version) (\(identity.buildNumber))")
                #if !os(watchOS)
                row("Branch", branchText, valueColor: identity.isDirty ? StTool.fx.tone : StTool.timer.tone)
                row("Config", identity.configuration)
                #endif
            }

            #if os(watchOS)
            // A tela do relógio é pequena: o splash fica até o OK.
            Button("OK", action: onDismiss)
                .buttonStyle(.borderedProminent)
                .tint(StTool.form.tone)
                .font(StFont.body(Self.okSize, .bold))
                .frame(maxWidth: .infinity)
                .padding(.top, Self.okPadding)
            #else
            Text("Toque para fechar")
                .font(StFont.body(Self.hintSize))
                .foregroundStyle(Color.stTextQuaternary)
                .padding(.top, Self.hintPadding)
            #endif
        }
        .frame(maxWidth: Self.contentWidth, alignment: .leading)
        .padding(.top, Self.topPadding)
    }

    private func row(_ label: String, _ value: String, valueColor: Color = .stTextPrimary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(StFont.body(Self.labelSize, .semibold))
                .foregroundStyle(Color.stTextTertiary)
                .frame(width: Self.labelWidth, alignment: .leading)

            Text(value)
                .font(StFont.code(Self.valueSize))
                .foregroundStyle(valueColor)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var badgeText: String {
        #if os(watchOS)
        // A configuração cabe no selo; assim "Versão" fica numa linha só.
        "DEV · \(identity.configuration.uppercased())"
        #else
        "BUILD DE DESENVOLVIMENTO"
        #endif
    }

    private var branchText: String {
        #if os(watchOS)
        "\(identity.branch) · \(identity.isDirty ? "local" : "limpo")"
        #else
        "\(identity.branch) · \(identity.isDirty ? "alterações locais" : "árvore limpa")"
        #endif
    }

    private var dateText: String {
        #if os(watchOS)
        // Sem ano nem segundos: cabe numa linha e dá para ler no pulso.
        identity.buildDate.formatted(
            Date.FormatStyle()
                .day(.twoDigits)
                .month(.twoDigits)
                .hour()
                .minute()
                .locale(Locale(identifier: "pt_BR"))
        )
        #else
        identity.buildDate.formatted(
            Date.FormatStyle(date: .numeric, time: .standard)
                .locale(Locale(identifier: "pt_BR"))
        )
        #endif
    }

    private var accessibilityText: String {
        "Build de desenvolvimento. Commit \(identity.commit), \(identity.commitSubject). "
            + "Compilada em \(dateText). Versão \(identity.version), build \(identity.buildNumber), "
            + "configuração \(identity.configuration). Toque para fechar."
    }

    // MARK: - Medidas

    #if os(watchOS)
    private static let contentWidth: CGFloat = 150
    private static let horizontalPadding: CGFloat = 6
    private static let verticalPadding: CGFloat = 2
    private static let topPadding: CGFloat = 10
    private static let glowRadius: CGFloat = 180
    private static let stackSpacing: CGFloat = 4
    private static let badgeSize: CGFloat = 8
    private static let badgeHorizontalPadding: CGFloat = 6
    private static let badgeVerticalPadding: CGFloat = 2
    private static let logoSize: CGFloat = 14
    private static let hashSize: CGFloat = 15
    private static let subjectSize: CGFloat = 9
    private static let subjectLines = 1
    private static let rowSpacing: CGFloat = 3
    private static let labelSize: CGFloat = 9
    private static let valueSize: CGFloat = 10
    private static let labelWidth: CGFloat = 34
    private static let dividerPadding: CGFloat = 0
    private static let okSize: CGFloat = 12
    private static let okPadding: CGFloat = 0
    #else
    private static let contentWidth: CGFloat = 380
    private static let horizontalPadding: CGFloat = 24
    private static let verticalPadding: CGFloat = 24
    private static let topPadding: CGFloat = 0
    private static let glowRadius: CGFloat = 520
    private static let stackSpacing: CGFloat = 14
    private static let badgeSize: CGFloat = 10
    private static let badgeHorizontalPadding: CGFloat = 10
    private static let badgeVerticalPadding: CGFloat = 5
    private static let logoSize: CGFloat = 34
    private static let hashSize: CGFloat = 26
    private static let subjectSize: CGFloat = 13
    private static let subjectLines = 2
    private static let rowSpacing: CGFloat = 6
    private static let labelSize: CGFloat = 12
    private static let valueSize: CGFloat = 13
    private static let labelWidth: CGFloat = 64
    private static let dividerPadding: CGFloat = 6
    private static let hintSize: CGFloat = 11
    private static let hintPadding: CGFloat = 10
    #endif
}

// MARK: - Apresentação

/// Mostra o splash uma vez por abertura do app e o remove sozinho.
private struct StBuildSplashModifier: ViewModifier {
    let identity: StBuildIdentity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPresented = true

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    StBuildSplash(identity: identity, onDismiss: dismiss)
                        .transition(.opacity)
                        .zIndex(1_000)
                }
            }
            .task {
                #if os(watchOS)
                // Sem tempo limite no relógio: só o OK (ou um toque) fecha.
                #else
                try? await Task.sleep(for: Duration.seconds(3.6))
                dismiss()
                #endif
            }
    }

    private func dismiss() {
        guard isPresented else { return }
        withAnimation(.easeOut(duration: reduceMotion ? 0.15 : 0.35)) {
            isPresented = false
        }
    }
}

extension View {
    /// Splash de desenvolvimento (Debug e builds locais de Release).
    func stBuildSplash(_ identity: StBuildIdentity) -> some View {
        #if DEBUG || SMARTIUM_BUILD_SPLASH
        modifier(StBuildSplashModifier(identity: identity))
        #else
        self
        #endif
    }
}
