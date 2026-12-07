import SwiftUI

// Sistema de diseño global para Nyxel v2.
// Paleta: negro profundo azulado + acento azul electrico (#00D4FF).
// Todo pasa por aqui: cambiar un token aqui = cambiar toda la app.

enum NyxelPalette {
    // Fondos — negro puro premium, sin tinte azul. Las elevaciones son
    // grises puros que se leen como "glass sobre vidrio".
    static let deep       = Color(hex: 0x000000)  // app background: puro negro
    static let surface    = Color(hex: 0x0B0B0D)  // card background
    static let surfaceHi  = Color(hex: 0x14141A)  // elevated card / modal
    static let surfaceTop = Color(hex: 0x1C1C24)  // highest z

    // Acento — azul electrico (uso MUY esporadico; la paleta es monocromo)
    static let accent     = Color(hex: 0x00D4FF)  // cyan brillante
    static let accentHi   = Color(hex: 0x40E5FF)  // highlight
    static let accentDeep = Color(hex: 0x0088CC)  // depth / shadow
    static func accentSoft(_ opacity: Double = 0.12) -> Color {
        Color(hex: 0x00D4FF).opacity(opacity)
    }

    // Texto
    static let textPrimary   = Color.white
    static let textSecondary = Color.white.opacity(0.70)
    static let textMuted     = Color.white.opacity(0.42)
    static let textDisabled  = Color.white.opacity(0.22)

    // Estados
    static let success = Color(hex: 0x00FF88)
    static let warning = Color(hex: 0xFFB800)
    static let danger  = Color(hex: 0xFF3366)

    // Separadores / bordes
    static let border    = Color.white.opacity(0.08)
    static let borderHi  = Color.white.opacity(0.14)
}

enum NyxelType {
    // Titulares
    static let display      = Font.system(size: 38, weight: .bold,      design: .rounded)
    static let title        = Font.system(size: 28, weight: .bold,      design: .rounded)
    static let sectionTitle = Font.system(size: 20, weight: .semibold,  design: .rounded)
    static let subtitle     = Font.system(size: 16, weight: .medium,    design: .default)

    // Cuerpo
    static let body         = Font.system(size: 15, weight: .regular,   design: .default)
    static let bodyBold     = Font.system(size: 15, weight: .semibold,  design: .default)
    static let caption      = Font.system(size: 12, weight: .regular,   design: .default)
    static let micro        = Font.system(size: 10, weight: .medium,    design: .default)

    // Monospace (hashes, IDs)
    static let mono         = Font.system(size: 13, weight: .regular,   design: .monospaced)
    static let monoSmall    = Font.system(size: 11, weight: .regular,   design: .monospaced)
}

enum NyxelSpacing {
    static let xs:   CGFloat = 4
    static let sm:   CGFloat = 8
    static let md:   CGFloat = 12
    static let lg:   CGFloat = 16
    static let xl:   CGFloat = 24
    static let xxl:  CGFloat = 32
    static let huge: CGFloat = 48
}

enum NyxelRadius {
    static let sm:   CGFloat = 8
    static let md:   CGFloat = 12
    static let lg:   CGFloat = 16
    static let xl:   CGFloat = 20
    static let pill: CGFloat = 999
}

// Helper para colores hex
extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >>  8) & 0xFF) / 255.0
        let b = Double( hex        & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

// Fondo global con degradado radial sutil (hace que la paleta no se vea plana).
struct NyxelBackground: View {
    var body: some View {
        ZStack {
            // Base: negro puro.
            Color.black.ignoresSafeArea()
            // Vignette blanca sutilisima en la esquina superior derecha —
            // simula luz ambiental cayendo sobre vidrio negro (efecto OLED).
            RadialGradient(
                colors: [Color.white.opacity(0.06), .clear],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 460
            )
            .ignoresSafeArea()
            // Reflejo gris opal en la parte inferior central para dar
            // profundidad sin tinte de color.
            RadialGradient(
                colors: [Color.white.opacity(0.03), .clear],
                center: .bottom,
                startRadius: 0,
                endRadius: 520
            )
            .ignoresSafeArea()
        }
    }
}
