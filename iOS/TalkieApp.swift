import SwiftUI

@main
struct TalkieApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    private let model = Services.shared.model
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.identity == nil { OnboardingView(model: model) } else { FriendListView(model: model) }
            }
            .noticeAlert(model)
            .followsScene(model)
            .onChange(of: phase) { _, phase in
                if phase == .active, !Services.shared.isDemo { AutoListen.shared.appBecameActive() }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Services.shared.start()
        if !Services.shared.isDemo { HomeListening.shared.start() }
        if !Services.shared.isDemo { Task { await AutoListen.shared.start() } }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Services.shared.received(pushToken: token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Notifications : \(error)")
    }
}
