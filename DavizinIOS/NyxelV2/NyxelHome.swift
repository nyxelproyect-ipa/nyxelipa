import SwiftUI

// NyxelHome — hero ahora es el visor 3D real (rouk3d.html) montado en un
// WKWebView. Toda la UI interactiva del hero (chips CABEZA/CUELLO/PECHO,
// luna, galería holo, rotación del personaje, selector Rouk/Fabele/Sakura)
// la pinta el HTML; aquí solo lo encuadramos.
//
// Jerarquía visual:
//   1) Top bar: titulo NYXEL+TV + "iOS 26.5.2" + ellipsis
//   2) Hero 3D (Hero3DWebView), 540 pt de alto, esquinas 24
//   3) Card "FREE FIRE · INFO DEL JUEGO [OB55]"
//   4) Tab bar inferior: Inicio / Estado / Recargas
//
// Reglas de layout (no negociables):
//   SIN GeometryReader, SIN .frame(width:), SIN .clipped(), SIN modales,
//   SIN .offset(x:) con x!=0, padding horizontal simetrico, maxWidth:.infinity
//   ANTES de .padding, LazyVGrid con GridItem(.flexible()).

struct NyxelHome: View {
    var onLogout: () -> Void = {}

    @State private var activeTab: HomeTab = .inicio

    enum HomeTab: String, CaseIterable, Identifiable {
        case inicio, estado, cuenta
        var id: String { rawValue }
    }

    // Opt-in a los botones manuales. Default OFF: la activación normal va
    // por atajos de iOS. Persiste en UserDefaults.
    @AppStorage("nyxel_v2_manual_mode") private var manualMode: Bool = false
    @AppStorage("nyxel_v2_antenna_mode") private var antennaMode: Bool = false
    @AppStorage("nyxel_v2_hologram") private var hologramEnabled: Bool = true
    @AppStorage("nyxel_v2_aimbot") private var aimbotEnabled: Bool = true
    @AppStorage("nyxel_v2_env_confirmed") private var envConfirmed: Bool = false
    @AppStorage("nyxel_v2_game_env") private var gameEnvRaw: String = NyxelGameEnv.ffMax.rawValue
    @State private var showSettings: Bool = false
    @State private var showEnvPrompt: Bool = false
    @State private var showExpiryToast: Bool = false
    @State private var showPreflight: Bool = false
    @State private var showShortcuts: Bool = false

    var body: some View {
        ZStack(alignment: .top) {
            NyxelHomeBlackGlassBackground()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    NyxelHomeTopBar(onLogout: onLogout, onSettings: { showSettings = true }, onShortcuts: { showShortcuts = true })
                    switch activeTab {
                    case .inicio:
                        NyxelHomeHeroCard()
                        if manualMode {
                            NyxelManualButtons(onInyectarRequest: { showPreflight = true })
                                .transition(.scale.combined(with: .opacity))
                        }
                    case .estado:
                        NyxelEstadoView()
                    case .cuenta:
                        NyxelCuentaView()
                    }
                    NyxelHomeTabBar(active: $activeTab)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }

            if showExpiryToast {
                NyxelGlassToast(
                    icon: "clock.badge.exclamationmark.fill",
                    title: "Tu licencia vence pronto",
                    text: "Menos de 24 h para renovar. No te quedes sin acceso.",
                    onClose: { withAnimation { showExpiryToast = false } }
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(10)
            }
        }
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
        .sheet(isPresented: $showEnvPrompt) {
            envPromptSheet
        }
        .sheet(isPresented: $showPreflight) {
            preflightSheet
        }
        .sheet(isPresented: $showShortcuts) {
            shortcutsSheet
        }
        .onAppear {
            if !envConfirmed { showEnvPrompt = true }
            syncBridgeGame(from: gameEnvRaw)
            if NyxelLicense.shared.shouldShowExpiryWarning() {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                    showExpiryToast = true
                }
            }
        }
        .onChange(of: gameEnvRaw) { newValue in
            // Cualquier cambio de entorno (prompt, menú, atajos) debe reflejarse en el
            // bridge que usa el inyector. Antes solo se sincronizaba en onAppear, así que
            // confirmar "Free Fire" dejaba el bridge en FF Max e inyectaba el juego equivocado.
            syncBridgeGame(from: newValue)
        }
    }

    private func syncBridgeGame(from raw: String) {
        let env = NyxelGameEnv(rawValue: raw) ?? .ffMax
        let bridgeGame: DavizinGame = env == .ffMax ? .freeFireMax : .freeFire
        if NyxelV2Bridge.shared.selectedGame != bridgeGame {
            NyxelV2Bridge.shared.setGame(bridgeGame)
        }
    }

    @ViewBuilder
    private var shortcutsSheet: some View {
        if #available(iOS 16.4, *) {
            NyxelShortcutsSheet(envRaw: gameEnvRaw, isPresented: $showShortcuts)
                .presentationDetents([.large])
                .presentationBackground(.black)
        } else {
            NyxelShortcutsSheet(envRaw: gameEnvRaw, isPresented: $showShortcuts)
        }
    }

    @ViewBuilder
    private var preflightSheet: some View {
        if #available(iOS 16.4, *) {
            NyxelPreflightSheet(envLabel: (NyxelGameEnv(rawValue: gameEnvRaw) ?? .ffMax).label,
                                 isPresented: $showPreflight)
                .presentationDetents([.fraction(0.55)])
                .presentationBackground(.black)
        } else {
            NyxelPreflightSheet(envLabel: (NyxelGameEnv(rawValue: gameEnvRaw) ?? .ffMax).label,
                                 isPresented: $showPreflight)
        }
    }

    @ViewBuilder
    private var envPromptSheet: some View {
        if #available(iOS 16.4, *) {
            NyxelEnvPromptSheet(gameEnvRaw: $gameEnvRaw, envConfirmed: $envConfirmed, isPresented: $showEnvPrompt)
                .presentationDetents([.fraction(0.5)])
                .presentationBackground(.black)
        } else {
            NyxelEnvPromptSheet(gameEnvRaw: $gameEnvRaw, envConfirmed: $envConfirmed, isPresented: $showEnvPrompt)
        }
    }

    @ViewBuilder
    private var settingsSheet: some View {
        if #available(iOS 16.4, *) {
            NyxelSettingsSheet(manualMode: $manualMode, antennaMode: $antennaMode, hologramEnabled: $hologramEnabled, aimbotEnabled: $aimbotEnabled)
                .presentationDetents([.medium, .large])
                .presentationBackground(.black)
        } else {
            NyxelSettingsSheet(manualMode: $manualMode, antennaMode: $antennaMode, hologramEnabled: $hologramEnabled, aimbotEnabled: $aimbotEnabled)
        }
    }
}

// MARK: - Env prompt sheet (primera vez — Free Fire Max o Normal)
private struct NyxelEnvPromptSheet: View {
    @Binding var gameEnvRaw: String
    @Binding var envConfirmed: Bool
    @Binding var isPresented: Bool
    @State private var pick: NyxelGameEnv = .ffMax

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                    Text("¿En cuál juegas?")
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Elige el entorno que usas en tu cuenta. Puedes cambiarlo después desde el topbar.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 20)

                VStack(spacing: 10) {
                    envOption(.ffMax, title: "Free Fire Max", subtitle: "Versión en HD · recomendada")
                    envOption(.ffNormal, title: "Free Fire", subtitle: "Versión normal · compatibilidad")
                }

                Spacer(minLength: 0)

                Button {
                    HapticsService.light()
                    gameEnvRaw = pick.rawValue
                    envConfirmed = true
                    NyxelLogStore.shared.append(.info, "Entorno confirmado: \(pick.label)")
                    isPresented = false
                } label: {
                    Text("Confirmar")
                        .font(.system(size: 15, weight: .heavy, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)],
                                    startPoint: .top, endPoint: .bottom))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }

    private func envOption(_ env: NyxelGameEnv, title: String, subtitle: String) -> some View {
        Button {
            HapticsService.light()
            pick = env
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.3), lineWidth: 1).frame(width: 22, height: 22)
                    if pick == env {
                        Circle().fill(Color.white).frame(width: 12, height: 12)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                }
                Spacer()
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(hex: 0x0B0B0D))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(pick == env ? Color.white.opacity(0.32) : Color.white.opacity(0.08), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Settings sheet — toggles discretos (modo manual, con antena).
private struct NyxelSettingsSheet: View {
    @Binding var manualMode: Bool
    @Binding var antennaMode: Bool
    @Binding var hologramEnabled: Bool
    @Binding var aimbotEnabled: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 14) {
                    HStack {
                        Text("AJUSTES").font(.system(size: 13, weight: .heavy, design: .rounded)).tracking(3)
                            .foregroundStyle(Color.white.opacity(0.95))
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.6))
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Color(hex: 0x14141A)))
                        }.buttonStyle(.plain)
                    }
                    .padding(.top, 16)

                    sectionLabel("GENERAL")
                    toggleRow(
                        title: "Modo manual",
                        subtitle: "Muestra botones PRE-FIRE / INYECTAR / LIMPIAR debajo del personaje. Si lo dejas apagado, solo usas atajos.",
                        isOn: $manualMode
                    )
                    toggleRow(
                        title: "Con antena",
                        subtitle: "Activa el modo con antena. Al apagarlo, se desactiva sin antena.",
                        isOn: $antennaMode
                    )

                    sectionLabel("FUNCIONES").padding(.top, 8)
                    toggleRow(
                        title: "Holograma",
                        subtitle: "Prende o apaga solo el holograma. Independiente del aimbot.",
                        isOn: $hologramEnabled
                    )
                    toggleRow(
                        title: "Aimbot",
                        subtitle: aimbotEnabled && !hologramEnabled
                            ? "Aimbot sin holograma (modo X)."
                            : "Prende o apaga solo el aimbot. Independiente del holograma.",
                        isOn: $aimbotEnabled
                    )

                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func sectionLabel(_ s: String) -> some View {
        HStack {
            Text(s)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(2)
                .foregroundStyle(Color.white.opacity(0.4))
            Spacer()
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Color.white)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(hex: 0x0B0B0D))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
        )
    }
}

// MARK: - Top bar
// NYXEL (blanco) + EL cola cyan. Debajo: "iOS 26.5.2". Derecha: icono + ellipsis.

private struct NyxelHomeTopBar: View {
    var onLogout: () -> Void
    var onSettings: () -> Void = {}
    var onShortcuts: () -> Void = {}
    @ObservedObject private var bridge = NyxelV2Bridge.shared
    @AppStorage("nyxel_v2_game_env") private var gameEnvRaw: String = NyxelGameEnv.ffMax.rawValue

    private var gameEnv: NyxelGameEnv {
        NyxelGameEnv(rawValue: gameEnvRaw) ?? .ffMax
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text("NYX")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [.white, Color(hex: 0xA8ADB7), .white], startPoint: .top, endPoint: .bottom))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("EL")
                        .font(.system(size: 34, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [NyxelPalette.accentHi, NyxelPalette.accentDeep, NyxelPalette.accent], startPoint: .top, endPoint: .bottom))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    statusPill
                    envPill
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // App icon badge
            Image("NyxelLogo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 36, height: 36)
                .accessibilityLabel("Logo NYXEL")

            // Configurar atajos — abre sheet con las 3 acciones
            Button {
                HapticsService.light()
                onShortcuts()
            } label: {
                Image(systemName: "circle.hexagongrid.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(height: 36)
                    .frame(maxWidth: 36)
                    .background(Circle().fill(NyxelHomeGlass.fill()))
                    .overlay(Circle().strokeBorder(NyxelHomeGlass.edge(), lineWidth: 0.8).allowsHitTesting(false))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Configurar atajos")

            // Settings (gear) → abre sheet con toggle de modo manual y más
            Button(action: onSettings) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(height: 36)
                    .frame(maxWidth: 36)
                    .background(Circle().fill(NyxelHomeGlass.fill()))
                    .overlay(Circle().strokeBorder(NyxelHomeGlass.edge(), lineWidth: 0.8).allowsHitTesting(false))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ajustes")

            // Menu (ellipsis)
            Menu {
                Button {} label: {
                    Label("Actualizar datos", systemImage: "arrow.clockwise")
                }
                Button {} label: {
                    Label("Cambiar Player ID", systemImage: "person.crop.circle")
                }
                Divider()
                Button(role: .destructive) {
                    onLogout()
                } label: {
                    Label("Cerrar sesión", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .frame(height: 36)
                    .frame(maxWidth: 36)
                    .background(Circle().fill(NyxelHomeGlass.fill()))
                    .overlay(Circle().strokeBorder(NyxelHomeGlass.edge(), lineWidth: 0.8).allowsHitTesting(false))
            }
            .accessibilityLabel("Opciones de NYXEL")
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var statusPill: some View {
        let s = NyxelLicense.shared.status
        return HStack(spacing: 4) {
            Circle().fill(s.color).frame(width: 6, height: 6)
                .shadow(color: s.color.opacity(0.6), radius: 4)
            Text(s.label)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(Color.white.opacity(0.85))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5))
    }

    private var envPill: some View {
        Menu {
            Button {
                gameEnvRaw = NyxelGameEnv.ffMax.rawValue
                bridge.setGame(.freeFireMax)
                NyxelLogStore.shared.append(.info, "Entorno seleccionado: Free Fire Max")
            } label: {
                Label("Free Fire Max", systemImage: gameEnv == .ffMax ? "checkmark" : "gamecontroller")
            }
            Button {
                gameEnvRaw = NyxelGameEnv.ffNormal.rawValue
                bridge.setGame(.freeFire)
                NyxelLogStore.shared.append(.info, "Entorno seleccionado: Free Fire")
            } label: {
                Label("Free Fire", systemImage: gameEnv == .ffNormal ? "checkmark" : "gamecontroller")
            }
        } label: {
            HStack(spacing: 4) {
                Circle().fill(NyxelPalette.success).frame(width: 5, height: 5)
                Text(gameEnv.short)
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.85))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(Color.white.opacity(0.06))
            )
            .overlay(
                Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5)
            )
        }
    }
}

// MARK: - Manual buttons (estilo OyeSiri: 2 pills icon+label, opt-in)
// Dos pills discretos: ACTIVAR (primary) + DESACTIVAR (secondary). Icono +
// label en mayúsculas. Solo se muestran si el usuario encendió "Modo manual"
// en los ajustes. Normalmente la activación va por atajos de iOS.

private struct NyxelManualButtons: View {
    var onInyectarRequest: () -> Void = {}
    @State private var isActive: Bool = false
    @AppStorage("nyxel_v2_game_env") private var gameEnvRaw: String = NyxelGameEnv.ffMax.rawValue

    private var gameEnv: NyxelGameEnv {
        NyxelGameEnv(rawValue: gameEnvRaw) ?? .ffMax
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                actionPill(label: "PRE-FIRE", icon: "flame.fill", primary: true, enabled: true) {
                    HapticsService.light()
                    SoundService.shared.playClick()
                    NyxelLogStore.shared.append(.info, "PRE-FIRE · abriendo \(gameEnv.label)")
                    if let url = URL(string: gameEnv.scheme) {
                        UIApplication.shared.open(url, options: [:]) { ok in
                            if !ok {
                                NyxelLogStore.shared.append(.warn, "No se pudo abrir \(gameEnv.label) (no instalado?)")
                            }
                        }
                    }
                }
                actionPill(label: "INYECTAR", icon: "bolt.fill", primary: true, enabled: !isActive) {
                    HapticsService.light()
                    onInyectarRequest()
                }
            }
            actionPill(label: "LIMPIAR", icon: "trash.fill", primary: false, enabled: true) {
                HapticsService.light()
                SoundService.shared.playClick()
                NyxelLogStore.shared.append(.info, "LIMPIAR · iniciando limpieza")
                NyxelV2Bridge.shared.clean { success, message in
                    if success {
                        NyxelLogStore.shared.append(.info, "LIMPIAR · OK: \(message)")
                        SoundService.shared.playDeactivationVoice()
                        NyxelNotify.deactivated()
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) { isActive = false }
                    } else {
                        NyxelLogStore.shared.append(.error, "LIMPIAR · FAIL: \(message)")
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func actionPill(label: String, icon: String, primary: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                Text(label)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(1.6)
            }
            .foregroundStyle(Color.white.opacity(enabled ? 1.0 : 0.38))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: primary
                                ? [Color(hex: 0x1C1C24), Color(hex: 0x05050A)]
                                : [Color(hex: 0x0E0E14), Color(hex: 0x030305)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.12), .clear],
                            startPoint: .top, endPoint: .center
                        )
                    )
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .stroke(Color.white.opacity(enabled ? 0.22 : 0.08), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.75), radius: 10, x: 0, y: 6)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - Hero card
// Monta el visor 3D real (rouk3d.html en WKWebView) — toda la interacción
// (chips, luna, holo gallery, selector de personaje, rotación) la pinta el HTML.

private struct NyxelHomeHeroCard: View {
    var body: some View {
        Hero3DWebView()
            .frame(maxWidth: .infinity)
            .frame(height: 540)
            .clipShape(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                    .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(0.8), radius: 12, x: 0, y: 6)
    }
}

// MARK: - Game info card
// FREE FIRE · INFO DEL JUEGO [OB55] + chip EN LINEA
// sub-card VERSION EXACTA 1.132.21 + grid JUGADOR / NIVEL / CLAN

private struct NyxelHomeGameInfoCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header row
            HStack(spacing: 8) {
                Image(systemName: "hexagon.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(NyxelPalette.accent)
                Text("FREE FIRE")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(NyxelPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("· INFO DEL JUEGO")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .tracking(1.0)
                    .foregroundStyle(NyxelPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("OB55")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(NyxelPalette.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(NyxelPalette.accentSoft(0.16)))
                    .overlay(Capsule().stroke(NyxelPalette.accent.opacity(0.45), lineWidth: 1))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Circle()
                        .fill(NyxelPalette.success)
                        .frame(height: 7)
                        .frame(maxWidth: 7)
                    Text("EN LÍNEA")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(NyxelPalette.success)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(NyxelPalette.success.opacity(0.12)))
                .overlay(Capsule().stroke(NyxelPalette.success.opacity(0.4), lineWidth: 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Sub-card: VERSION EXACTA
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(NyxelPalette.accent)
                    Text("VERSIÓN EXACTA")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(1.3)
                        .foregroundStyle(NyxelPalette.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(NyxelPalette.deep.opacity(0.7)))
                .overlay(Capsule().stroke(NyxelPalette.border, lineWidth: 1))

                Text("1.132.21")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundStyle(NyxelPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text("App 1.132.1 · OB55")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(NyxelPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NyxelRadius.md)
                    .fill(NyxelPalette.deep.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.md)
                    .stroke(NyxelPalette.border, lineWidth: 1)
            )

            // 3-column grid: JUGADOR / NIVEL / CLAN
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10),
                          GridItem(.flexible(), spacing: 10),
                          GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                infoMini(icon: "person.fill", label: "JUGADOR", value: "Safiro91018")
                infoMini(icon: "star.fill",   label: "NIVEL",   value: "NV.51")
                infoMini(icon: "crown.fill",  label: "CLAN",    value: "NO TIENE")
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.lg)
                .fill(NyxelPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg)
                .stroke(NyxelPalette.border, lineWidth: 1)
        )
    }

    private func infoMini(icon: String, label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(NyxelPalette.accent)
                Text(label)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(NyxelPalette.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(NyxelPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 64)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.sm)
                .fill(NyxelPalette.surfaceHi)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.sm)
                .stroke(NyxelPalette.border, lineWidth: 1)
        )
    }
}

// MARK: - Tab bar (mock, no navegacion)

private struct NyxelHomeTabBar: View {
    @Binding var active: NyxelHome.HomeTab

    var body: some View {
        HStack(spacing: 10) {
            tabCard(.inicio, icon: "scope",             label: "Inicio")
            tabCard(.estado, icon: "waveform.path.ecg", label: "Estado")
            tabCard(.cuenta, icon: "person.crop.circle.fill", label: "Cuenta")
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func tabCard(_ tab: NyxelHome.HomeTab, icon: String, label: String) -> some View {
        let isActive = (tab == active)
        return Button {
            let h = UIImpactFeedbackGenerator(style: .light); h.impactOccurred()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { active = tab }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.45))
                Text(label)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(isActive ? Color.white : Color.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                    .fill(
                        NyxelHomeGlass.fill(active: isActive)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(isActive ? 0.14 : 0.08), .clear],
                            startPoint: .top, endPoint: .center
                        )
                    )
                    .blendMode(.plusLighter)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                    .strokeBorder(NyxelHomeGlass.edge(active: isActive), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: isActive ? NyxelPalette.accent.opacity(0.20) : .black.opacity(0.75), radius: 10, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }
}

// Home-only black glass design. No interactive overlays.
private enum NyxelHomeGlass {
    static func fill(active: Bool = false) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: active ? Color(hex: 0x234C59) : Color(hex: 0x3B3E44), location: 0),
            .init(color: Color(hex: 0x141518), location: 0.22),
            .init(color: Color(hex: 0x020203), location: 0.62),
            .init(color: Color(hex: 0x101216), location: 0.90),
            .init(color: active ? Color(hex: 0x10404E) : Color(hex: 0x292C32), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
    static func edge(active: Bool = false) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: active ? NyxelPalette.accentHi : Color.white.opacity(0.78), location: 0),
            .init(color: Color.white.opacity(0.22), location: 0.34),
            .init(color: Color.white.opacity(0.12), location: 0.67),
            .init(color: active ? NyxelPalette.accent : Color.white.opacity(0.55), location: 1)
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Cuenta view (LICENSE STATUS + DEVICE + LOGS, BlackGlass)
// Datos interactivos por ahora — se cablean al motor real más tarde.

private struct NyxelCuentaView: View {
    @ObservedObject private var store = NyxelLogStore.shared
    @State private var copied: Bool = false

    private var buildNumber: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "dev"
    }
    private var shortVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0"
    }

    var body: some View {
        VStack(spacing: 14) {
            cuentaHeader
            licenseCard
            deviceCard
            logsCard
        }
        .frame(maxWidth: .infinity)
    }

    private var cuentaHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Color.white).frame(width: 6, height: 6)
                Text("CONFIGURACIÓN")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            Text("Cuenta")
                .font(.system(size: 34, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            Text("Licencia, dispositivo y logs.")
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var licenseCard: some View {
        cardShell {
            HStack {
                Text("LICENSE STATUS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Spacer()
            }

            HStack(alignment: .center) {
                Text("ACTIVA")
                    .font(.system(size: 42, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Spacer()
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NyxelPalette.success.opacity(0.22))
                        .frame(width: 48, height: 48)
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(NyxelPalette.success)
                }
            }

            VStack(spacing: 10) {
                row("KEY",       value: "••••••••1D30", mono: true)
                row("PLAN",      value: "semana")
                row("DURACIÓN",  value: "7 días")
                row("ACTIVADA",  value: "02 Dec 2026 at 4:19 PM")
                row("EXPIRA",    value: "09 Dec 2026 at 4:00 PM")
                row("RESTANTE",  value: "6d 23h")
            }
            .padding(.top, 6)

            HStack(spacing: 10) {
                statChip(label: "BUILD", value: buildNumber)
                statChip(label: "VERSION", value: shortVersion)
            }
            .padding(.top, 4)
        }
    }

    private var deviceCard: some View {
        cardShell {
            HStack {
                Text("DEVICE")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Spacer()
            }
            row("MODEL", value: "iPhone18,3")
            row("iOS",   value: "27.2.1")
            HStack {
                Text("COMPATIBILITY")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(1.5)
                    .foregroundStyle(Color.white.opacity(0.55))
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(NyxelPalette.success)
                    Text("SUPPORTED")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(1.2)
                        .foregroundStyle(NyxelPalette.success)
                }
            }
        }
    }

    private var logsCard: some View {
        cardShell {
            HStack {
                Text("LOGS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Text("· \(store.entries.count)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.4))
                Spacer()
                logAction(icon: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copiado" : "Copiar") {
                    HapticsService.light()
                    UIPasteboard.general.string = store.entries
                        .map { "\($0.time) · \($0.level.rawValue) · \($0.text)" }
                        .joined(separator: "\n")
                    withAnimation(.easeOut(duration: 0.18)) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        withAnimation(.easeOut(duration: 0.2)) { copied = false }
                    }
                }
                logAction(icon: "trash", label: "Limpiar") {
                    HapticsService.light()
                    withAnimation(.easeOut(duration: 0.18)) { store.clear() }
                }
            }

            if store.entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.35))
                    Text("Sin registros")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Text("Los logs volverán a aparecer cuando el motor actúe.")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.white.opacity(0.35))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                VStack(spacing: 8) {
                    ForEach(store.entries.suffix(30)) { entry in
                        logLineFromStore(entry)
                    }
                }
                .padding(.top, 4)
            }

            Text("Motor NX-v2 · los eventos aparecen en tiempo real.")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.4))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func logAction(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .bold))
                Text(label).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.white.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private func logLineFromStore(_ entry: NyxelLogStore.Entry) -> some View {
        let lvl: LogLevel = {
            switch entry.level {
            case .info:  return .info
            case .warn:  return .warn
            case .error: return .error
            case .idle:  return .idle
            }
        }()
        return logLine(time: entry.time, level: lvl, text: entry.text)
    }

    enum LogLevel { case info, warn, error, idle
        var color: Color {
            switch self {
            case .info:  return NyxelPalette.success
            case .warn:  return NyxelPalette.warning
            case .error: return NyxelPalette.danger
            case .idle:  return Color.white.opacity(0.35)
            }
        }
    }

    private func logLine(time: String, level: LogLevel, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(time)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.4))
                .frame(width: 32, alignment: .leading)
            Circle()
                .fill(level.color)
                .frame(width: 6, height: 6)
                .padding(.top, 5)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
        )
    }

    private func row(_ label: String, value: String, mono: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(1.5)
                .foregroundStyle(Color.white.opacity(0.55))
            Spacer()
            Text(value)
                .font(mono
                      ? .system(size: 14, weight: .semibold, design: .monospaced)
                      : .system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    private func statChip(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(1.8)
                .foregroundStyle(Color.black.opacity(0.55))
            Text(value)
                .font(.system(size: 22, weight: .heavy, design: .rounded))
                .foregroundStyle(.black)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
        )
    }

    @ViewBuilder
    private func cardShell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .fill(NyxelHomeGlass.fill())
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
                .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }
}

// MARK: - Estado view (placeholder)

private struct NyxelEstadoView: View {
    @ObservedObject private var counter = NyxelInjectCounter.shared
    @ObservedObject private var bridge = NyxelV2Bridge.shared
    @State private var logs: [String] = []
    @State private var timer: Timer?

    var body: some View {
        VStack(spacing: 14) {
            infoCard
            modesCard
            logsCard
        }
        .onAppear {
            logs = NyxelActivityLog.recentEntries
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
                logs = NyxelActivityLog.recentEntries
            }
        }
        .onDisappear { timer?.invalidate() }
    }

    private var injectionMethodLabel: String {
        let v = NyxelDeviceInfo.versionTuple
        if NyxelSupportPolicy.requiresPairingTunnel(major: v.major, minor: v.minor, patch: v.patch, build: NyxelSupportPolicy.currentBuild) {
            return "AirLift (túnel pairing)"
        }
        return "MCM Container (directo)"
    }

    private var supportStatusLabel: String {
        NyxelSupportPolicy.isCurrentSystemSupported ? "Soportado" : "No soportado"
    }

    private var supportStatusColor: Color {
        NyxelSupportPolicy.isCurrentSystemSupported ? NyxelPalette.success : Color.red
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(NyxelPalette.accent)
                Text("SESIÓN")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(.white)
            }
            estadoRow("Key", value: KeyValidator.currentSessionToken ?? "—")
            estadoRow("Plan", value: "Activa")
            Divider().background(Color.white.opacity(0.1))
            estadoRow("Dispositivo", value: NyxelDeviceInfo.deviceModel)
            estadoRow("Modelo", value: NyxelDeviceInfo.displayMachineName)
            estadoRow("iOS", value: NyxelDeviceInfo.osVersion)
            estadoRow("Build iOS", value: NyxelSupportPolicy.currentBuild)
            estadoRow("Build App", value: KeyValidator.getAppBuild())
            estadoRow("HWID", value: String(KeyValidator.getDeviceHWID().prefix(12)) + "…")
            Divider().background(Color.white.opacity(0.1))
            estadoRow("Compatibilidad", value: supportStatusLabel, color: supportStatusColor)
            estadoRow("Método inyección", value: injectionMethodLabel)
            estadoRow("Rango soportado", value: NyxelSupportPolicy.supportedRangesDescription)
            Divider().background(Color.white.opacity(0.1))
            estadoRow("Juego", value: bridge.selectedGame == .freeFireMax ? "Free Fire MAX" : "Free Fire")
            estadoRow("Modo seleccionado", value: bridge.selectedMode?.label ?? "—")
            estadoRow("Inyecciones hoy", value: "\(counter.today)")
            let rem = bridge.remainingSeconds
            let h = rem / 3600; let m = (rem % 3600) / 60
            estadoRow("Tiempo restante", value: rem > 0 ? "\(h)h \(m)m" : "—")
            estadoRow("Modos cargados", value: "\(DavizinModeCatalog.enabledModes(for: bridge.selectedGame).count)")
            estadoRow("Archivos", value: "\(KeyValidator.cachedFiles.count)")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).fill(NyxelHomeGlass.fill()))
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1).allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }

    private var modesCard: some View {
        let modes = DavizinModeCatalog.enabledModes(for: bridge.selectedGame)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "target")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(NyxelPalette.accent)
                Text("MODOS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(.white)
                Spacer()
                Text("\(modes.count) activos")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            if modes.isEmpty {
                Text("No hay modos disponibles.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.5))
            } else {
                ForEach(modes) { mode in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(mode.enabled ? NyxelPalette.success : Color.white.opacity(0.3))
                            .frame(width: 6, height: 6)
                        Text(mode.label)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                        Spacer()
                        Text(mode.id)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.4))
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).fill(NyxelHomeGlass.fill()))
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1).allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }

    private var logsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(NyxelPalette.success)
                Text("LOGS")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(.white)
                Spacer()
                Text("\(logs.count) entradas")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(logs.enumerated()), id: \.offset) { _, entry in
                        logRow(entry)
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).fill(NyxelHomeGlass.fill()))
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1).allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }

    private func logRow(_ entry: String) -> some View {
        let parts = entry.split(separator: " ", maxSplits: 2)
        let time = parts.count >= 2 ? String(parts[1].prefix(8)) : ""
        let msg = parts.count >= 3 ? String(parts[2]) : entry
        let lower = msg.lowercased()
        let color: Color =
            lower.contains("error") || lower.contains("falló") || lower.contains("rechazado") ? Color.red
            : lower.contains("warn") || lower.contains("simulador") ? NyxelPalette.warning
            : lower.contains("exitoso") || lower.contains("activa") || lower.contains("supported") || lower.contains("completado") || lower.contains("inject: ok") ? NyxelPalette.success
            : lower.contains("inject") || lower.contains("inyect") || lower.contains("mcm") || lower.contains("airlift") ? NyxelPalette.accent
            : Color.white.opacity(0.7)
        let icon: String =
            lower.contains("error") || lower.contains("falló") ? "xmark.circle.fill"
            : lower.contains("warn") ? "exclamationmark.triangle.fill"
            : lower.contains("exitoso") || lower.contains("completado") ? "checkmark.circle.fill"
            : lower.contains("inject") || lower.contains("inyect") ? "syringe.fill"
            : lower.contains("kv:") || lower.contains("login") ? "network"
            : ""
        return HStack(alignment: .top, spacing: 4) {
            Text(time)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.35))
                .frame(width: 55, alignment: .leading)
            if !icon.isEmpty {
                Image(systemName: icon)
                    .font(.system(size: 8))
                    .foregroundStyle(color)
                    .frame(width: 12)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
            Text(msg)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func estadoRow(_ label: String, value: String, color: Color = .white) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.5))
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }
}

// MARK: - Atajos rápidos (de un toque, con glass banner tras activar)

private struct NyxelShortcutsCard: View {
    var onInyectar: () -> Void = {}
    @AppStorage("nyxel_v2_game_env") private var gameEnvRaw: String = NyxelGameEnv.ffMax.rawValue

    private var gameEnv: NyxelGameEnv {
        NyxelGameEnv(rawValue: gameEnvRaw) ?? .ffMax
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "circle.circle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                Text("ASSISTIVETOUCH")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(2)
                    .foregroundStyle(Color.white.opacity(0.85))
                Spacer()
                Text("1 toque")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
            }

            HStack(spacing: 8) {
                shortcut(icon: "bolt.fill", label: "Inyectar") {
                    HapticsService.light()
                    onInyectar()
                }
                shortcut(icon: "trash.fill", label: "Limpiar") {
                    HapticsService.light()
                    SoundService.shared.playClick()
                    NyxelLogStore.shared.append(.info, "LIMPIAR (atajo) · iniciando")
                    NyxelV2Bridge.shared.clean { success, message in
                        if success {
                            NyxelLogStore.shared.append(.info, "LIMPIAR · OK: \(message)")
                            SoundService.shared.playDeactivationVoice()
                            NyxelNotify.deactivated()
                        } else {
                            NyxelLogStore.shared.append(.error, "LIMPIAR · FAIL: \(message)")
                        }
                    }
                }
                shortcut(icon: "gamecontroller.fill", label: "Abrir \(gameEnv == .ffMax ? "Max" : "FF")") {
                    HapticsService.light()
                    NyxelLogStore.shared.append(.info, "ATAJO · abriendo \(gameEnv.label)")
                    NyxelNotify.preFireOpened()
                    if let url = URL(string: gameEnv.scheme) {
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Agrégalos a la bolita de AssistiveTouch (Ajustes › Accesibilidad › Tocar › AssistiveTouch) para activarlos desde dentro del juego, sin abrir Nyxel.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    HapticsService.light()
                    if let url = URL(string: "App-Prefs:root=ACCESSIBILITY") {
                        UIApplication.shared.open(url, options: [:], completionHandler: nil)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .bold))
                        Text("Abrir Accesibilidad")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .fill(NyxelHomeGlass.fill())
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.08), .clear], startPoint: .top, endPoint: .center))
                .blendMode(.plusLighter).allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
                .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1).allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.75), radius: 14, x: 0, y: 6)
    }

    private func shortcut(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Text(label)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Color.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center))
                    .blendMode(.plusLighter).allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.7), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shortcuts sheet (configurar atajos para AssistiveTouch)

private struct NyxelShortcutsSheet: View {
    let envRaw: String
    @Binding var isPresented: Bool
    @Environment(\.dismiss) private var dismiss

    private var env: NyxelGameEnv { NyxelGameEnv(rawValue: envRaw) ?? .ffMax }

    private var openEntry: ShortcutEntry {
        .init(
            title: "Abrir \(env.label)",
            subtitle: "Lanza el juego directamente",
            icon: "gamecontroller.fill",
            deepLink: env == .ffMax ? "freefiremax://" : "freefire://"
        )
    }

    private var injectEntry: ShortcutEntry {
        .init(title: "Inyectar", subtitle: "Aplica el holograma", icon: "bolt.fill",
              deepLink: "nyxelext://inject")
    }

    private var cleanEntry: ShortcutEntry {
        .init(title: "Limpiar", subtitle: "Restaura el asset original", icon: "trash.fill",
              deepLink: "nyxelext://clean")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Circle().fill(Color.white).frame(width: 6, height: 6)
                                Text("ACCESIBILIDAD")
                                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                                    .tracking(2)
                                    .foregroundStyle(Color.white.opacity(0.85))
                            }
                            Text("Configurar atajos")
                                .font(.system(size: 28, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.6))
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Color(hex: 0x14141A)))
                        }.buttonStyle(.plain)
                    }
                    .padding(.top, 10)

                    Text("Cada card trae el link directo de la acción. Copia el link, crea un atajo con una sola acción 'Abrir URL' y pégalo. Luego lo asignas a la bolita de AssistiveTouch.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    shortcutCard(openEntry)
                    shortcutCard(injectEntry)
                    shortcutCard(cleanEntry)

                    openAccessibilityButton
                        .padding(.top, 6)

                    stepGuide

                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 18)
            }
        }
    }

    struct ShortcutEntry {
        let title: String
        let subtitle: String
        let icon: String
        let deepLink: String
    }

    @State private var copiedLink: String = ""

    @ViewBuilder
    private func shortcutCard(_ e: ShortcutEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            cardHeader(e)
            linkPill(e)
            openEditorButton(e)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardHighlight)
        .overlay(cardStroke)
    }

    private func cardHeader(_ e: ShortcutEntry) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 40, height: 40)
                Image(systemName: e.icon)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text(e.subtitle).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            Spacer()
        }
    }

    private func linkPill(_ e: ShortcutEntry) -> some View {
        let isCopied = copiedLink == e.deepLink
        return Button {
            HapticsService.light()
            UIPasteboard.general.string = e.deepLink
            copiedLink = e.deepLink
            let link = e.deepLink
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                if copiedLink == link { copiedLink = "" }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.65))
                Text(e.deepLink)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: 4)
                copyBadge(isCopied: isCopied)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.12), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func copyBadge(isCopied: Bool) -> some View {
        if isCopied {
            HStack(spacing: 3) {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
                Text("COPIADO").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(0.8)
            }
            .foregroundStyle(NyxelPalette.success)
        } else {
            HStack(spacing: 3) {
                Image(systemName: "doc.on.doc").font(.system(size: 10, weight: .bold))
                Text("COPIAR").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(0.8)
            }
            .foregroundStyle(Color.white.opacity(0.65))
        }
    }

    private func openEditorButton(_ e: ShortcutEntry) -> some View {
        Button {
            HapticsService.light()
            UIPasteboard.general.string = e.deepLink
            copiedLink = e.deepLink
            if let url = URL(string: "shortcuts://create-shortcut") {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill").font(.system(size: 12, weight: .bold))
                Text("Crear atajo con este link").font(.system(size: 12, weight: .heavy, design: .rounded))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).fill(NyxelHomeGlass.fill())
    }
    private var cardHighlight: some View {
        RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
            .fill(LinearGradient(colors: [Color.white.opacity(0.08), .clear], startPoint: .top, endPoint: .center))
            .blendMode(.plusLighter).allowsHitTesting(false)
    }
    private var cardStroke: some View {
        RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous)
            .strokeBorder(NyxelHomeGlass.edge(), lineWidth: 1).allowsHitTesting(false)
    }

    private var openAccessibilityButton: some View {
        Button {
            HapticsService.light()
            if let url = URL(string: "App-Prefs:root=ACCESSIBILITY") {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "circle.circle.fill").font(.system(size: 14, weight: .bold))
                Text("Abrir Accesibilidad → AssistiveTouch").font(.system(size: 13, weight: .heavy, design: .rounded))
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.22), lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }

    private var stepGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CÓMO").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(2)
                .foregroundStyle(Color.white.opacity(0.5))
            step(1, "Toca el link de la card → se copia.")
            step(2, "Abre Atajos → + → Añadir acción → busca 'Abrir URL' → pega el link → ponle nombre → Listo.")
            step(3, "Repite con las 3 cards (Abrir, Inyectar, Limpiar).")
            step(4, "Accesibilidad → AssistiveTouch → Personalizar menú principal → agrega cada atajo a la bolita.")
            step(5, "Dentro del juego, bolita → acción. Nyxel actúa sin abrirse.")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).fill(Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: NyxelRadius.lg, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)").font(.system(size: 11, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(0.12)))
            Text(t).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Glass toast (aviso superior)

private struct NyxelGlassToast: View {
    let icon: String
    let title: String
    let text: String
    var onClose: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(NyxelPalette.warning)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                Text(text).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }.buttonStyle(.plain)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(NyxelHomeGlass.fill())
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center))
                .blendMode(.plusLighter).allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(NyxelPalette.warning.opacity(0.5), lineWidth: 0.8).allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(0.85), radius: 18, x: 0, y: 10)
    }
}

// MARK: - Pre-flight sheet (check antes de inyectar)

private struct NyxelPreflightSheet: View {
    let envLabel: String
    @Binding var isPresented: Bool
    @ObservedObject private var bridge = NyxelV2Bridge.shared
    @State private var licenseOk = false
    @State private var licenseDetail = "Verificando..."
    @State private var envOk = false
    @State private var envDetail = "Verificando..."
    @State private var gameOk = false
    @State private var gameDetail = "Verificando..."
    @State private var isInjecting = false
    @State private var resultMessage: String?
    @Environment(\.dismiss) private var dismiss

    var allPassed: Bool { licenseOk && envOk && gameOk }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 16) {
                VStack(spacing: 4) {
                    Text("CHECK PRE-VUELO")
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(2.2)
                        .foregroundStyle(Color.white.opacity(0.7))
                    Text("Antes de inyectar")
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                }
                .padding(.top, 18)
                .frame(maxWidth: .infinity, alignment: .center)

                VStack(spacing: 10) {
                    checkRow(title: "Licencia activa", subtitle: licenseDetail, isOk: licenseOk)
                    checkRow(title: "Entorno confirmado", subtitle: envDetail, isOk: envOk)
                    checkRow(title: "Juego listo", subtitle: gameDetail, isOk: gameOk)
                }

                if let msg = resultMessage {
                    Text(msg)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(bridge.operationState == .succeeded(msg) ? NyxelPalette.success : NyxelPalette.warning)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }

                Spacer(minLength: 0)

                Button {
                    HapticsService.medium()
                    isInjecting = true
                    NyxelLogStore.shared.append(.info, "INYECTAR · motor NX-v2 · check OK — iniciando")
                    bridge.inject { success, message in
                        isInjecting = false
                        resultMessage = message
                        if success {
                            SoundService.shared.playActivationVoice()
                            NyxelNotify.activated()
                            NyxelLogStore.shared.append(.info, "INYECTAR · OK: \(message)")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                isPresented = false
                            }
                        } else {
                            NyxelLogStore.shared.append(.error, "INYECTAR · FAIL: \(message)")
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isInjecting {
                            ProgressView().scaleEffect(0.8).tint(.white)
                        } else {
                            Image(systemName: "bolt.fill")
                        }
                        Text(isInjecting ? "Inyectando..." : (allPassed ? "Inyectar ahora" : "Esperando checks..."))
                    }
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle((allPassed && !isInjecting) ? .white : Color.white.opacity(0.4))
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [Color(hex: 0x1C1C24), Color(hex: 0x05050A)], startPoint: .top, endPoint: .bottom))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity((allPassed && !isInjecting) ? 0.32 : 0.1), lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!allPassed || isInjecting)

                Button { isPresented = false } label: {
                    Text("Cancelar")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .disabled(isInjecting)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .onAppear {
            bridge.runPreflight { result in
                withAnimation(.easeOut(duration: 0.25)) {
                    HapticsService.light()
                    licenseOk = result.licenseOk
                    licenseDetail = result.licenseDetail
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    withAnimation(.easeOut(duration: 0.25)) {
                        HapticsService.light()
                        envOk = result.envOk
                        envDetail = result.envDetail
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    withAnimation(.easeOut(duration: 0.25)) {
                        HapticsService.light()
                        gameOk = result.gameOk
                        gameDetail = result.gameDetail
                    }
                }
            }
        }
    }

    private func checkRow(title: String, subtitle: String, isOk: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isOk ? NyxelPalette.success.opacity(0.18) : Color.white.opacity(0.06))
                    .frame(width: 32, height: 32)
                if isOk {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(NyxelPalette.success)
                } else {
                    ProgressView().scaleEffect(0.7).tint(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x0B0B0D))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
        )
    }
}

private struct NyxelHomeBlackGlassBackground: View {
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
