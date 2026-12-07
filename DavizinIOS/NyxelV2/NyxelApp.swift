import SwiftUI

// NyxelApp — wizard de 3 pasos (LICENCIA → UDID → HOME).
// BlackGlass en todo: nada de cyan en botones ni en inputs. Mismo lenguaje
// visual que NyxelHome.

struct NyxelApp: View {
    enum Step: Int, CaseIterable {
        case license = 0
        case udid = 1
        case uidff = 2
        case home = 3

        var label: String {
            switch self {
            case .license: return "LICENCIA"
            case .udid:    return "UDID"
            case .uidff:   return "UID FF"
            case .home:    return "HOME"
            }
        }
        var number: String {
            switch self {
            case .license: return "1"
            case .udid:    return "2"
            case .uidff:   return "3"
            case .home:    return "4"
            }
        }
    }

    @State private var step: Step = .license
    @AppStorage("nyxel_v2_license") private var license: String = ""
    @AppStorage("nyxel_v2_udid")    private var udid: String = ""
    @State private var uidff: String = ""
    @State private var loginError: String?
    @State private var isValidating: Bool = false
    @ObservedObject private var bridge = NyxelV2Bridge.shared

    var body: some View {
        ZStack {
            NyxelAppBlackGlassBackground()

            if step == .home {
                NyxelHome(onLogout: {
                    bridge.logout()
                    license = ""
                    udid = ""
                    uidff = ""
                    step = .license
                })
            } else if bridge.isAutoLogging {
                VStack(spacing: 16) {
                    ProgressView().scaleEffect(1.2).tint(.white)
                    Text("Restaurando sesión...")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(NyxelPalette.textSecondary)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 24) {
                        header
                        stepPills
                        currentCard
                        Spacer(minLength: 24)
                        footer
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            if bridge.isLoggedIn {
                step = .home
            } else if bridge.isAutoLogging {
                // wait for auto-login to finish
            } else if !license.isEmpty && !udid.isEmpty {
                isValidating = true
                bridge.login(key: license) { success, _ in
                    isValidating = false
                    if success { step = .home }
                }
            }
        }
        .onReceive(bridge.$isLoggedIn) { loggedIn in
            if loggedIn && step != .home {
                step = .home
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 12) {
            Image("NyxelLogo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
                .accessibilityLabel("Logo NYXEL")
            .frame(maxWidth: .infinity, alignment: .center)

            Text("NYXEL")
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .foregroundStyle(NyxelPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .center)

            Text("NYXEL")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .tracking(6)
                .foregroundStyle(NyxelPalette.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .center)

            Text("ACCESS CONTROL")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .tracking(4)
                .foregroundStyle(Color.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: Step pills

    private var stepPills: some View {
        HStack(spacing: 6) {
            pill(.license)
            connector(isDone: step.rawValue > Step.license.rawValue)
            pill(.udid)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func pill(_ s: Step) -> some View {
        let isCurrent = (s == step)
        let isDone = (s.rawValue < step.rawValue)
        let dotFill: Color = isDone ? NyxelPalette.success
            : (isCurrent ? Color.white : Color.white.opacity(0.08))
        let dotStroke: Color = isDone ? NyxelPalette.success
            : (isCurrent ? Color.white.opacity(0.85) : NyxelPalette.border)
        let labelColor: Color = isCurrent ? NyxelPalette.textPrimary
            : (isDone ? NyxelPalette.textSecondary : NyxelPalette.textMuted)

        return VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(dotFill)
                    .frame(width: 26, height: 26)
                Circle()
                    .stroke(dotStroke, lineWidth: 1)
                    .frame(width: 26, height: 26)
                if isDone {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.black)
                } else {
                    Text(s.number)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(isCurrent ? Color.black : NyxelPalette.textMuted)
                }
            }
            Text(s.label)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
    }

    private func connector(isDone: Bool) -> some View {
        Rectangle()
            .fill(isDone ? NyxelPalette.success : NyxelPalette.border)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
    }

    // MARK: Current card

    @ViewBuilder private var currentCard: some View {
        switch step {
        case .license: licenseCard
        case .udid:    udidCard
        case .uidff:   EmptyView()
        case .home:    EmptyView()
        }
    }

    // MARK: License card

    private var licenseCard: some View {
        cardShell {
            Text("Acceso privado")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(NyxelPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Introduce tu clave para activar la sesion.")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(NyxelPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("CLAVE DE LICENCIA")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .tracking(1.6)
                .foregroundStyle(NyxelPalette.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)

            inputRow(
                icon: "key.fill",
                placeholder: "Escribe tu clave de licencia...",
                text: $license,
                trailing: AnyView(pasteButton(for: $license))
            )

            if isValidating {
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.8).tint(.white)
                    Text("Validando...")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(NyxelPalette.textSecondary)
                }
                .frame(maxWidth: .infinity).frame(height: 48)
            } else {
                primaryButton(title: "Continuar", icon: "arrow.right") {
                    guard !license.isEmpty else { return }
                    loginError = nil
                    isValidating = true
                    bridge.login(key: license) { success, error in
                        isValidating = false
                        if success {
                            step = .udid
                        } else {
                            loginError = error
                        }
                    }
                }
            }

            if let error = loginError {
                Text(error)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(NyxelPalette.warning)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            secondaryButton(title: "COMPRAR KEY  —  Por WhatsApp", icon: "cart.fill")

            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.65))
                    Text("Tu key se valida de forma segura.")
                        .font(.system(size: 12))
                        .foregroundStyle(NyxelPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Text("Conexion cifrada TLS  ·  validacion en el servidor")
                    .font(.system(size: 11))
                    .foregroundStyle(NyxelPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.top, 4)
        }
    }

    // MARK: UDID card

    private var udidCard: some View {
        cardShell {
            Text("Verificacion del dispositivo")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(NyxelPalette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Licencia verificada. Introduce el UDID de este iPhone para abrir la sesion del Estudio.")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(NyxelPalette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Chip row: license badge + masked key
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(NyxelPalette.success)
                    Text("Licencia  ·  semana")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NyxelPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 999)
                        .fill(NyxelPalette.success.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999)
                        .stroke(NyxelPalette.success.opacity(0.35), lineWidth: 1)
                )

                Spacer(minLength: 0)

                Text("••••••••1D30")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(NyxelPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .center)

            // Helper + Obtener UDID
            HStack(spacing: 8) {
                Text("UDID DEL DISPOSITIVO")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .tracking(1.6)
                    .foregroundStyle(NyxelPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                Spacer(minLength: 0)

                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .bold))
                    Text("Obtener UDID")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white.opacity(0.75))
            }
            .frame(maxWidth: .infinity, alignment: .center)

            inputRow(
                icon: "doc.on.clipboard",
                placeholder: "Pega el UDID",
                text: $udid,
                trailing: AnyView(pasteButton(for: $udid))
            )

            primaryButton(title: "Verificar y entrar", icon: "shield.fill") {
                if !udid.isEmpty {
                    NyxelActivityLog.record("V2: UDID ingresado, entrando a home")
                    step = .home
                }
            }

            HStack(spacing: 10) {
                borderedButton(title: "Comprobar aprobacion") { }
                borderedButton(title: "Volver") { step = .license }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "shield.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .padding(.top, 2)
                Text("El UDID se envia al Estudio solo para aprobar tu dispositivo. No se muestra en la interfaz.")
                    .font(.system(size: 12))
                    .foregroundStyle(NyxelPalette.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    // MARK: Card shell

    @ViewBuilder
    private func cardShell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .fill(NyxelAppGlass.fill())
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.08), .clear],
                        startPoint: .top, endPoint: .center
                    )
                )
                .blendMode(.plusLighter)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .strokeBorder(NyxelAppGlass.edge(), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }

    // MARK: Input row

    private func inputRow(icon: String, placeholder: String, text: Binding<String>, trailing: AnyView?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))

            TextField("", text: text, prompt: Text(placeholder).foregroundColor(NyxelPalette.textMuted))
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(NyxelPalette.textPrimary)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let trailing = trailing {
                trailing
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                .fill(Color(hex: 0x0B0B0D))
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.8)
        )
    }

    private func pasteButton(for binding: Binding<String>) -> some View {
        Button {
            if let s = UIPasteboard.general.string {
                binding.wrappedValue = s
            }
        } label: {
            Text("PEGAR")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .tracking(1)
                .foregroundStyle(Color.white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 999, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .buttonStyle(.plain)
    }

    // MARK: Buttons (BlackGlass — mismo lenguaje que los pills ACTIVAR/DESACTIVAR)

    private func primaryButton(title: String, icon: String?, action: @escaping () -> Void = {}) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 54)
            .background(
                RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), .clear],
                            startPoint: .top, endPoint: .center
                        )
                    )
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                    .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.8), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func secondaryButton(title: String, icon: String?, action: @escaping () -> Void = {}) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .foregroundStyle(Color.white.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x0E0E14), Color(hex: 0x030305)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func borderedButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(NyxelPalette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .center)
                .frame(height: 42)
                .background(
                    RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                        .fill(Color(hex: 0x0B0B0D))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: NyxelRadius.md, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 4) {
            Text("Conexion segura con el servidor del Estudio")
                .font(.system(size: 11))
                .foregroundStyle(NyxelPalette.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .center)

            Text("NYXEL  ·  v2.0.0 (\(buildNumber))  ·  motor NX-v2")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(NyxelPalette.textDisabled)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var buildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "NyxelBuildNumber") as? String) ?? "dev"
    }
}

// MARK: - BlackGlass helpers para el wizard (espejo de NyxelHomeGlass)

private enum NyxelAppGlass {
    static func fill() -> LinearGradient {
        LinearGradient(stops: [
            .init(color: Color(hex: 0x1C1C24), location: 0),
            .init(color: Color(hex: 0x0B0B0D), location: 0.35),
            .init(color: Color(hex: 0x020203), location: 0.75),
            .init(color: Color(hex: 0x101216), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
    static func edge() -> LinearGradient {
        LinearGradient(stops: [
            .init(color: Color.white.opacity(0.55), location: 0),
            .init(color: Color.white.opacity(0.14), location: 0.5),
            .init(color: Color.white.opacity(0.32), location: 1)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct NyxelAppBlackGlassBackground: View {
    var body: some View {
        ZStack {
            Color.black
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: Color(hex: 0x16181C), location: 0.19),
                .init(color: Color(hex: 0x363940), location: 0.205),
                .init(color: Color(hex: 0x101114), location: 0.24),
                .init(color: .black, location: 0.43),
                .init(color: Color(hex: 0x0B0C0E), location: 0.76),
                .init(color: Color(hex: 0x2C2F35), location: 0.79),
                .init(color: .black, location: 0.90)
            ], startPoint: .topTrailing, endPoint: .bottomLeading)
            RadialGradient(colors: [Color.white.opacity(0.09), .clear], center: .topLeading, startRadius: 0, endRadius: 260)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
