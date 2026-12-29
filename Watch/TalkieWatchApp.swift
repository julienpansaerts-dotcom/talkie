import SwiftUI
import WatchKit

@main
struct TalkieWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate
    private let model = Services.shared.model

    var body: some Scene {
        WindowGroup {
            Group {
                if model.identity == nil { WatchOnboarding(model: model) } else { WatchFriendList(model: model) }
            }
            .noticeAlert(model)
            .followsScene(model)
        }
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() { Services.shared.start() }

    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        Services.shared.received(pushToken: deviceToken)
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        print("Notifications : \(error)")
    }
}
