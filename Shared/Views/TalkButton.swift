import SwiftUI

/// Le gros bouton jaune : appuyer, parler, relâcher.
struct TalkButton: View {
    let model: AppModel
    let friend: Friend
    @GestureState private var isTouching = false

    private var isRecording: Bool {
        if case .recording(friend.id, _) = model.activity { true } else { false }
    }
    private var isPlaying: Bool { model.activity == .playing(friend.id) }

    var body: some View {
        ZStack {
            Circle()
                .fill(friend.available ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(.gray.opacity(0.35)))
            Circle()
                .strokeBorder(.white.opacity(isRecording || isPlaying ? 0.9 : 0), lineWidth: 5)
            label.foregroundStyle(friend.available ? .black : .secondary)
        }
        .scaleEffect(isRecording ? 1 : 0.92)
        .animation(.spring(duration: 0.25), value: isRecording)
        .contentShape(Circle())
        // GestureState retombe aussi si le système annule le geste (appel, alerte…).
        .gesture(DragGesture(minimumDistance: 0).updating($isTouching) { _, state, _ in state = true })
        .onChange(of: isTouching) { _, touching in
            if touching { model.pressBegan(friend) } else { model.pressEnded() }
        }
        .onDisappear { model.pressEnded() }
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(isRecording ? "Arrêter de parler" : "Parler à \(friend.name)")
        // VoiceOver : un appui pour commencer, un autre pour finir.
        .accessibilityAction { isRecording ? model.pressEnded() : model.pressBegan(friend) }
    }

    @ViewBuilder private var label: some View {
        if case .recording(friend.id, let since) = model.activity {
            VStack(spacing: 2) {
                Image(systemName: "waveform")
                    .font(.system(size: 34, weight: .bold))
                    .symbolEffect(.variableColor.iterative)
                Text(since, style: .timer).font(.footnote.monospacedDigit().bold())
            }
        } else if isPlaying {
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 34, weight: .bold))
                .symbolEffect(.variableColor.iterative)
        } else if model.activity == .preparing(friend.id) {
            ProgressView().tint(.black)
        } else {
            Text(friend.available ? "PARLER" : "ABSENT")
                .font(.system(.title3, design: .rounded, weight: .heavy))
                .minimumScaleFactor(0.6)
                .padding(8)
        }
    }
}

/// Une ligne d'état sous le bouton.
struct TalkStatus: View {
    let model: AppModel
    let friend: Friend

    var body: some View {
        Group {
            if model.unsent?.to == friend.id {
                Button("Pas envoyé · Renvoyer", systemImage: "arrow.clockwise") { model.resend() }
            } else if case .recording(friend.id, _) = model.activity {
                Text("En direct")
            } else if model.activity == .playing(friend.id) {
                Text("\(friend.name) te parle")
            } else if !friend.available {
                Text("Pas disponible")
            } else if model.lastHeard[friend.id] != nil {
                Button("Réécouter", systemImage: "gobackward") { model.replay(friend) }
            } else {
                Text("Maintiens pour parler")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .lineLimit(1)
    }
}

extension View {
    /// Alerte commune pour `model.notice`.
    func noticeAlert(_ model: AppModel) -> some View {
        alert(model.notice ?? "", isPresented: Binding(
            get: { model.notice != nil },
            set: { if !$0 { model.notice = nil } }
        )) { Button("OK") {} }
    }

    /// Écoute les messages tant que l'app est à l'écran.
    func followsScene(_ model: AppModel) -> some View { modifier(SceneFollower(model: model)) }
}

private struct SceneFollower: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active: model.setActive(true)
            case .background: model.setActive(false)
            default: break // écran tamisé, poignet baissé : on continue d'écouter
            }
        }
    }
}

enum Avatar {
    static let choices = ["🦊", "🐼", "🐯", "🐸", "🦉", "🐙", "🦄", "🐢", "🌸", "🌵", "🚀", "⚡️", "🎸", "⚽️", "🍕", "👑"]
}
