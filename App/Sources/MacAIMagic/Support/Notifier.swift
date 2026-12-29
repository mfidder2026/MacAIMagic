import AppKit
import UserNotifications

/// macOS notifications: a task is done, needs approval, or went wrong. A click opens its conversation.
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// The conversation a click on a notification asks to open.
    @Published var openRequest: UUID?
    private var asked = false

    /// Only in the app itself: the test runner has no bundle that macOS can give notifications to.
    private var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    func setUp() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        func action(_ a: CallOffers.Answer, _ title: String) -> UNNotificationAction { UNNotificationAction(identifier: a.rawValue, title: title) }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Question.start.rawValue, actions: [action(.yes, L("Opnemen")), action(.no, L("Niet nu")), action(.never, L("Nooit voor deze app"))], intentIdentifiers: []),
            UNNotificationCategory(identifier: Question.stop.rawValue, actions: [action(.yes, L("Stop de opname")), action(.no, L("Ga door"))], intentIdentifiers: []),
        ])
    }

    /// A question about a call: record it, or stop. Without a sound; the buttons answer it.
    enum Question: String { case start = "call-start", stop = "call-stop" }
    var answered: ((CallOffers.Answer) -> Void)?

    func ask(_ q: Question, title: String, body: String, id: String) { post(title: title, body: body, conversation: nil, id: id, question: q) }

    func withdraw(_ id: String) {
        guard available else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Asks macOS now, when the user turns on something that will notify.
    func permit() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(title: String, body: String, conversation: UUID?, id: String = UUID().uuidString, question: Question? = nil) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        let send = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = String(body.prefix(240))
            if let question { content.categoryIdentifier = question.rawValue } else { content.sound = .default }
            if let conversation { content.userInfo = ["conversation": conversation.uuidString] }
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        if asked { send(); return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { send() }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let id = (response.notification.request.content.userInfo["conversation"] as? String).flatMap(UUID.init(uuidString:))
        let question = Question(rawValue: response.notification.request.content.categoryIdentifier), answer = CallOffers.Answer(rawValue: response.actionIdentifier)
        Task { @MainActor in
            if question != nil {
                if let answer { self.answered?(answer); return }
                // a click beside the buttons: the card on the page asks the same
                AppNavigator.shared.pane = .meetings
            }
            NSApp.activate(ignoringOtherApps: true)
            for w in NSApp.windows where w.canBecomeMain { w.makeKeyAndOrderFront(nil) }
            if let id { self.openRequest = id }
        }
        done()
    }

    /// Also while the app is in front: a task finishing in the background is worth seeing.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
