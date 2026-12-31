import SwiftUI
import WatchKit

@main
struct TalkieWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate
    private let model = Services.shared.model
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.identity == nil { WatchOnboarding(model: model) } else { WatchFriendList(model: model) }
            }
            .noticeAlert(model)
            .followsScene(model)
            .onChange(of: phase, initial: true) { _, phase in
                guard phase == .active, !Services.shared.isDemo else { return }
                Standby.shared.appBecameActive()
                Task { await HomeReminder.update() }
            }
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        Services.shared.start()
        Services.shared.model.onStandbyMessage = { error in
            Standby.shared.received(error: error)
        }
    }

    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        Services.shared.received(pushToken: deviceToken)
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        print("Notifications : \(error)")
    }
}
