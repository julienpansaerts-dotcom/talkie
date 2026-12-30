import Foundation

/// Espace partagé entre l'app iPhone et son module de notification.
enum AppGroup {
    static let id = "group.com.julienpansaerts.talkie"

    /// iOS y cherche les sons de notification créés par le module.
    private static var sounds: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)?
            .appendingPathComponent("Library/Sounds", isDirectory: true)
    }

    /// Enregistre un son et renvoie son nom, à donner à la notification.
    static func save(sound: Data) throws -> String {
        guard let sounds else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        deleteSounds(olderThan: 120)
        // La date dans le nom sert au ménage.
        let name = "\(Int(Date.now.timeIntervalSince1970))-\(UUID().uuidString).wav"
        // Lisible iPhone verrouillé, tant qu'il a été déverrouillé une fois depuis son démarrage.
        try sound.write(to: sounds.appendingPathComponent(name),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return name
    }

    static func deleteSounds(olderThan age: TimeInterval) {
        guard let sounds, let names = try? FileManager.default.contentsOfDirectory(atPath: sounds.path) else { return }
        for name in names {
            guard let date = name.split(separator: "-").first.flatMap({ Double($0) }),
                  Date.now.timeIntervalSince1970 - date >= age else { continue }
            try? FileManager.default.removeItem(at: sounds.appendingPathComponent(name))
        }
    }

    // MARK: Diagnostic

    private static let journalKey = "journalNotification"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: id) }

    static var journal: [String] { defaults?.stringArray(forKey: journalKey) ?? [] }

    static func note(_ event: String) {
        let time = Date.now.formatted(.dateTime.day().month().hour().minute().second())
        defaults?.set(Array((journal + ["\(time) · \(event)"]).suffix(40)), forKey: journalKey)
    }
}
