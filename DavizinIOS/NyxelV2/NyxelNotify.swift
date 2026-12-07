import UIKit
import UserNotifications

// NyxelNotify — banner "glass" cuando el usuario activa/limpia desde los
// atajos estando dentro del juego. Reusa el banner nativo de iOS, que ya
// es glass en iOS 16+.

enum NyxelNotify {
    static func activated()   { fire() }
    static func deactivated() { fire() }
    static func preFireOpened() { /* sin ruido */ }

    /// Lanza SIEMPRE una notificacion minima: solo una palomita grande. iOS
    /// mete el icono de la app automaticamente, pero el cuerpo lo
    /// controlamos nosotros — nada de textos largos.
    private static func fire() {
        // Limpia primero lo pendiente y lo ya entregado para que no se
        // amontonen con los avisos viejos de otras compilaciones.
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        center.removeAllPendingNotificationRequests()

        let content = UNMutableNotificationContent()
        content.title = ""
        content.body  = "✔︎"
        content.sound = .default
        content.threadIdentifier = "nyxel.v2.action"
        let request = UNNotificationRequest(
            identifier: "nyxel.v2.tick",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.1, repeats: false)
        )
        center.add(request, withCompletionHandler: nil)
    }
}
