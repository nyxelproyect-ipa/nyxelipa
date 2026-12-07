import UIKit

final class NyxelShortcutsSetupController: UIViewController {

    private let accentColor = UIColor(red: 0.18, green: 0.71, blue: 1.0, alpha: 1.0)
    private let greenColor  = UIColor(red: 0.20, green: 0.84, blue: 0.47, alpha: 1.0)
    private let redColor    = UIColor(red: 0.95, green: 0.30, blue: 0.30, alpha: 1.0)

    private var statusDot: UIView!
    private var statusLabel: UILabel!
    private var injectButton: UIButton!
    private var cleanButton: UIButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blur)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: view.topAnchor),
            blur.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = UIColor.white.withAlphaComponent(0.4)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        // — Header —
        let header = makeLabel("ATAJOS RÁPIDOS", size: 11, weight: .heavy, color: accentColor, spacing: 0.3)
        header.textAlignment = .center

        let title = makeLabel("Panel de control", size: 22, weight: .bold, color: .white)
        title.textAlignment = .center

        // — Status indicator —
        let statusRow = makeStatusRow()

        // — Glass action cards —
        let glassCard = makeGlassCard()

        // — Quick Actions tip —
        let tipCard = makeTipCard()

        // — Manual shortcuts section —
        let manualHeader = makeLabel("CREAR ATAJO EN PANTALLA", size: 10, weight: .heavy, color: UIColor.white.withAlphaComponent(0.35), spacing: 0.3)
        manualHeader.textAlignment = .center

        let urlCards = UIStackView()
        urlCards.axis = .vertical
        urlCards.spacing = 8
        let urls: [(String, String, String)] = [
            ("Inyectar", "nyxelext://inject", "bolt.fill"),
            ("Limpiar", "nyxelext://clean", "arrow.uturn.backward"),
            ("Automático", "nyxelext://auto", "play.fill"),
            ("Abrir Free Fire", "nyxelext://open-ff", "flame.fill"),
            ("Abrir Free Fire MAX", "nyxelext://open-ffmax", "flame.circle.fill"),
        ]
        for (i, item) in urls.enumerated() {
            urlCards.addArrangedSubview(makeURLCard(title: item.0, url: item.1, icon: item.2, tag: i))
        }

        let openBtn = UIButton(type: .system)
        openBtn.setTitle("  ABRIR APP ATAJOS", for: .normal)
        openBtn.setImage(UIImage(systemName: "square.on.square"), for: .normal)
        openBtn.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        openBtn.tintColor = UIColor.white.withAlphaComponent(0.6)
        openBtn.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        openBtn.layer.cornerRadius = 10
        openBtn.contentEdgeInsets = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        openBtn.addTarget(self, action: #selector(openShortcutsApp), for: .touchUpInside)

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let container = UIStackView(arrangedSubviews: [
            header, title, statusRow, glassCard, tipCard,
            manualHeader, urlCards, openBtn
        ])
        container.axis = .vertical
        container.spacing = 16
        container.setCustomSpacing(6, after: header)
        container.setCustomSpacing(14, after: title)
        container.setCustomSpacing(20, after: statusRow)
        container.setCustomSpacing(16, after: glassCard)
        container.setCustomSpacing(24, after: tipCard)
        container.setCustomSpacing(10, after: manualHeader)
        container.setCustomSpacing(14, after: urlCards)
        container.translatesAutoresizingMaskIntoConstraints = false

        scroll.addSubview(container)
        view.addSubview(scroll)
        view.addSubview(closeButton)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            closeButton.widthAnchor.constraint(equalToConstant: 32),
            closeButton.heightAnchor.constraint(equalToConstant: 32),
            scroll.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            container.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            container.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -32),
        ])

        updateStatusUI()
    }

    // MARK: - Status Row

    private func makeStatusRow() -> UIView {
        let card = UIView()
        card.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.1).cgColor

        statusDot = UIView()
        statusDot.layer.cornerRadius = 5
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        statusLabel = UILabel()
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(statusDot)
        card.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            statusDot.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            statusDot.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            statusDot.widthAnchor.constraint(equalToConstant: 10),
            statusDot.heightAnchor.constraint(equalToConstant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 10),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            card.heightAnchor.constraint(equalToConstant: 48),
        ])
        return card
    }

    private func updateStatusUI() {
        let isActive = NyxelCleanupFlow.stage == .needsCleaning
            || NyxelCleanupFlow.stage == .waitingForReturn

        statusDot.backgroundColor = isActive ? greenColor : redColor
        statusLabel.text = isActive ? "OPCIÓN ACTIVADA" : "OPCIÓN DESACTIVADA"
        statusLabel.textColor = isActive ? greenColor : redColor

        statusDot.layer.shadowColor = (isActive ? greenColor : redColor).cgColor
        statusDot.layer.shadowRadius = 6
        statusDot.layer.shadowOpacity = 0.8
        statusDot.layer.shadowOffset = .zero

        injectButton?.alpha = isActive ? 0.4 : 1.0
        injectButton?.isEnabled = !isActive
        cleanButton?.alpha = isActive ? 1.0 : 0.4
        cleanButton?.isEnabled = isActive
    }

    // MARK: - Glass Card (activate / deactivate)

    private func makeGlassCard() -> UIView {
        let outer = UIView()
        outer.clipsToBounds = true
        outer.layer.cornerRadius = 20
        outer.layer.cornerCurve = .continuous
        outer.layer.borderWidth = 0.5
        outer.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor

        let innerBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        innerBlur.translatesAutoresizingMaskIntoConstraints = false
        outer.addSubview(innerBlur)

        injectButton = makeGlassButton(
            icon: "bolt.fill",
            title: "Activar",
            subtitle: "Inyectar config",
            action: #selector(injectTapped)
        )

        cleanButton = makeGlassButton(
            icon: "xmark.circle",
            title: "Desactivar",
            subtitle: "Limpiar sesión",
            action: #selector(cleanTapped)
        )

        let autoButton = makeGlassButton(
            icon: "play.fill",
            title: "Automático",
            subtitle: "Todo en uno",
            action: #selector(autoTapped)
        )

        let openFFButton = makeGlassButton(
            icon: "flame.fill",
            title: "Free Fire",
            subtitle: "Abrir juego",
            action: #selector(openFFTapped)
        )

        let openFFMaxButton = makeGlassButton(
            icon: "flame.circle.fill",
            title: "Free Fire MAX",
            subtitle: "Abrir juego",
            action: #selector(openFFMaxTapped)
        )

        let topRow = UIStackView(arrangedSubviews: [injectButton, cleanButton])
        topRow.axis = .horizontal
        topRow.spacing = 10
        topRow.distribution = .fillEqually

        let openRow = UIStackView(arrangedSubviews: [openFFButton, openFFMaxButton])
        openRow.axis = .horizontal
        openRow.spacing = 10
        openRow.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [topRow, autoButton, openRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        outer.addSubview(stack)

        NSLayoutConstraint.activate([
            innerBlur.topAnchor.constraint(equalTo: outer.topAnchor),
            innerBlur.leadingAnchor.constraint(equalTo: outer.leadingAnchor),
            innerBlur.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
            innerBlur.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
            stack.topAnchor.constraint(equalTo: outer.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: outer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: outer.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: outer.bottomAnchor, constant: -16),
        ])
        return outer
    }

    private func makeGlassButton(icon: String, title: String, subtitle: String, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.backgroundColor = UIColor.white.withAlphaComponent(0.07)
        btn.layer.cornerRadius = 14
        btn.layer.cornerCurve = .continuous
        btn.layer.borderWidth = 0.5
        btn.layer.borderColor = UIColor.white.withAlphaComponent(0.1).cgColor
        btn.addTarget(self, action: action, for: .touchUpInside)

        let iconBg = UIView()
        iconBg.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        iconBg.layer.cornerRadius = 12
        iconBg.isUserInteractionEnabled = false
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        let iconImg = UIImageView(image: UIImage(systemName: icon))
        iconImg.tintColor = .white
        iconImg.contentMode = .scaleAspectFit
        iconImg.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconImg)

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLbl.textColor = .white
        titleLbl.isUserInteractionEnabled = false

        let subLbl = UILabel()
        subLbl.text = subtitle
        subLbl.font = .systemFont(ofSize: 11, weight: .regular)
        subLbl.textColor = UIColor.white.withAlphaComponent(0.45)
        subLbl.isUserInteractionEnabled = false

        btn.addSubview(iconBg)
        btn.addSubview(titleLbl)
        btn.addSubview(subLbl)

        titleLbl.translatesAutoresizingMaskIntoConstraints = false
        subLbl.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 72),
            iconBg.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 12),
            iconBg.centerYAnchor.constraint(equalTo: btn.centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 36),
            iconBg.heightAnchor.constraint(equalToConstant: 36),
            iconImg.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconImg.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),
            iconImg.widthAnchor.constraint(equalToConstant: 16),
            iconImg.heightAnchor.constraint(equalToConstant: 16),
            titleLbl.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 10),
            titleLbl.topAnchor.constraint(equalTo: btn.topAnchor, constant: 18),
            subLbl.leadingAnchor.constraint(equalTo: titleLbl.leadingAnchor),
            subLbl.topAnchor.constraint(equalTo: titleLbl.bottomAnchor, constant: 2),
        ])
        return btn
    }

    // MARK: - Actions

    @objc private func injectTapped() {
        dismiss(animated: true) {
            self.triggerAction(.inject)
        }
    }

    @objc private func cleanTapped() {
        dismiss(animated: true) {
            self.triggerAction(.clean)
        }
    }

    @objc private func autoTapped() {
        dismiss(animated: true) {
            self.triggerAction(.auto)
        }
    }

    @objc private func openFFTapped() {
        dismiss(animated: true) {
            self.triggerAction(.openFF)
        }
    }

    @objc private func openFFMaxTapped() {
        dismiss(animated: true) {
            self.triggerAction(.openFFMax)
        }
    }

    private func triggerAction(_ action: NyxelAutoAction) {
        NyxelAutoInjectCoordinator.shared.setPending(action)
        NotificationCenter.default.post(name: .nyxelIntentTriggered, object: nil)
    }

    // MARK: - Tip Card

    private func makeTipCard() -> UIView {
        let card = UIView()
        card.backgroundColor = accentColor.withAlphaComponent(0.06)
        card.layer.cornerRadius = 12
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = accentColor.withAlphaComponent(0.15).cgColor

        let iconView = UIImageView(image: UIImage(systemName: "hand.tap.fill"))
        iconView.tintColor = accentColor
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = "Mantén presionado el ícono de la app para acciones rápidas desde la pantalla de inicio."
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = UIColor.white.withAlphaComponent(0.5)
        label.numberOfLines = 0

        let row = UIStackView(arrangedSubviews: [iconView, label])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
        return card
    }

    // MARK: - URL Cards (manual shortcuts)

    private func makeURLCard(title: String, url: String, icon: String, tag: Int) -> UIView {
        let card = UIView()
        card.backgroundColor = UIColor.white.withAlphaComponent(0.04)
        card.layer.cornerRadius = 10
        card.layer.cornerCurve = .continuous

        let iconView = UIImageView(image: UIImage(systemName: icon))
        iconView.tintColor = UIColor.white.withAlphaComponent(0.4)
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = title
        titleLbl.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLbl.textColor = UIColor.white.withAlphaComponent(0.6)

        let urlLbl = UILabel()
        urlLbl.text = url
        urlLbl.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        urlLbl.textColor = UIColor.white.withAlphaComponent(0.3)

        let textStack = UIStackView(arrangedSubviews: [titleLbl, urlLbl])
        textStack.axis = .vertical
        textStack.spacing = 1

        let copyBtn = UIButton(type: .system)
        copyBtn.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyBtn.tintColor = accentColor
        copyBtn.tag = tag
        copyBtn.addTarget(self, action: #selector(copyURLTapped(_:)), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [iconView, textStack, copyBtn])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            copyBtn.widthAnchor.constraint(equalToConstant: 36),
            copyBtn.heightAnchor.constraint(equalToConstant: 36),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        return card
    }

    private let urlSchemes = ["nyxelext://inject", "nyxelext://clean", "nyxelext://auto", "nyxelext://open-ff", "nyxelext://open-ffmax"]

    @objc private func copyURLTapped(_ sender: UIButton) {
        guard sender.tag < urlSchemes.count else { return }
        UIPasteboard.general.string = urlSchemes[sender.tag]
        DavizinToastCenter.shared.show(title: "Enlace copiado", subtitle: urlSchemes[sender.tag], kind: .success)
    }

    @objc private func openShortcutsApp() {
        if let url = URL(string: "shortcuts://create-shortcut") {
            UIApplication.shared.open(url)
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    // MARK: - Helpers

    private func makeLabel(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor, spacing: CGFloat? = nil) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        if let spacing {
            let attr = NSMutableAttributedString(string: text)
            attr.addAttribute(.kern, value: spacing, range: NSRange(location: 0, length: text.count))
            label.attributedText = attr
        } else {
            label.text = text
        }
        return label
    }
}
