import SwiftUI

struct WatchOnboarding: View {
    let model: AppModel
    @State private var name = ""
    @State private var emoji = Avatar.choices[0]
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    Image(systemName: "iphone.and.arrow.forward").font(.largeTitle).foregroundStyle(.tint)
                    Text("Ouvre Talkie sur ton iPhone").font(.headline)
                    Text("Ta montre se configurera toute seule.").font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("Sans iPhone") { standalone }.padding(.top, 6)
                }
                .multilineTextAlignment(.center)
            }
            .navigationTitle("Talkie")
        }
    }

    private var standalone: some View {
        Form {
            TextField("Ton prénom", text: $name)
            Picker("Avatar", selection: $emoji) {
                ForEach(Avatar.choices, id: \.self) { Text($0) }
            }
            Button("Commencer") {
                isWorking = true
                Task {
                    if await model.signUp(name: name, emoji: emoji) { await Services.shared.requestPermissions() }
                    isWorking = false
                }
            }
            .disabled(isWorking || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}

struct WatchFriendList: View {
    @Bindable var model: AppModel
    @State private var isAdding = false
    private let standby = Standby.shared

    var body: some View {
        NavigationStack {
            List {
                if let me = model.me {
                    Toggle("Disponible", isOn: Binding(
                        get: { me.available },
                        set: { value in Task { await model.update(available: value) } }
                    ))
                    .tint(.accentColor)
                    NavigationLink { StandbyView() } label: {
                        VStack(alignment: .leading) {
                            Text("Rester à l'écoute")
                            StandbyStatus().font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .listItemTint(standby.isOn ? Color.accentColor.opacity(0.35) : nil)
                }
                if model.isOffline { Label("Pas de connexion", systemImage: "wifi.slash").foregroundStyle(.orange) }
                if !model.hasLoaded && !model.isOffline { ProgressView().frame(maxWidth: .infinity) }
                ForEach(model.friends) { friend in
                    WatchFriendRow(model: model, friend: friend)
                        .swipeActions {
                            Button("Retirer", systemImage: "trash", role: .destructive) {
                                Task { await model.remove(friend) }
                            }
                        }
                }
                Button("Ajouter un ami", systemImage: "plus") { isAdding = true }
                NavigationLink("Diagnostic") { WatchJournal() }
            }
            .navigationTitle("Talkie")
            .navigationDestination(item: $model.openFriendID) { WatchTalkView(model: model, friendID: $0) }
            .sheet(isPresented: $isAdding) { WatchAddFriend(model: model) }
        }
    }
}

private struct StandbyStatus: View {
    private let standby = Standby.shared

    var body: some View {
        if !standby.isNeeded {
            Text("Même poignet baissé")
        } else if !standby.isOn {
            Text("En pause")
        } else if standby.isAlways {
            Text("En continu")
        } else {
            Text("Jusqu'à \(standby.until, style: .time)")
        }
    }
}

private struct StandbyView: View {
    @Bindable private var standby = Standby.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if standby.isNeeded {
                Button("Arrêter", systemImage: "stop.fill", role: .destructive) {
                    standby.stop()
                    dismiss()
                }
            }
            Section {
                ForEach(ListenLength.allCases) { length in
                    Button(length.title) {
                        standby.listen(length)
                        dismiss()
                    }
                }
            } footer: {
                Text("La voix sort toute seule, même poignet baissé. En continu : rouvre Talkie au moins une fois par heure. "
                    + "Use plus de batterie.")
            }
            Section {
                Picker("Durée", selection: $standby.conversationLength) {
                    ForEach(ListenLength.allCases.filter { $0 != .always }) { Text($0.title) }
                }
            } header: {
                Text("Après une notification")
            } footer: {
                Text("Quand tu touches la notification d'un proche, la conversation reste ouverte.")
            }
        }
        .navigationTitle("Écoute")
    }
}

private struct WatchJournal: View {
    private let standby = Standby.shared

    var body: some View {
        List {
            if standby.journal.isEmpty { Text("Rien pour l'instant").foregroundStyle(.secondary) }
            ForEach(Array(standby.journal.reversed().enumerated()), id: \.offset) { Text($1).font(.footnote) }
            ShareLink(item: standby.journal.joined(separator: "\n"))
        }
        .navigationTitle("Diagnostic")
    }
}

private struct WatchFriendRow: View {
    let model: AppModel
    let friend: Friend

    var body: some View {
        switch friend.status {
        case .friend:
            Button { model.openFriendID = friend.id } label: { label(friend.available ? "Disponible" : "Absent") }
                .listItemTint(friend.available ? Color.accentColor.opacity(0.35) : nil)
        case .invited:
            label("Invitation envoyée").opacity(0.6)
        case .incoming:
            VStack(alignment: .leading) {
                label("Veut te parler")
                HStack {
                    Button("Refuser", systemImage: "xmark") { Task { await model.remove(friend) } }
                    Button("Accepter", systemImage: "checkmark") { Task { await model.accept(friend) } }
                        .tint(.accentColor)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
            }
        }
    }

    private func label(_ status: String) -> some View {
        HStack {
            Text(friend.emoji).font(.title2)
            VStack(alignment: .leading) {
                Text(friend.name).font(.headline).lineLimit(1)
                Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            let count = model.waitingCount(from: friend.id)
            if count > 0 { Text("\(count)").font(.footnote.bold()).padding(6).background(.red, in: Circle()) }
        }
    }
}

private struct WatchTalkView: View {
    let model: AppModel
    let friendID: String

    var body: some View {
        if let friend = model.friend(friendID) {
            VStack(spacing: 4) {
                TalkButton(model: model, friend: friend)
                TalkStatus(model: model, friend: friend)
            }
            .navigationTitle("\(friend.emoji) \(friend.name)")
        }
    }
}

private struct WatchAddFriend: View {
    let model: AppModel
    @State private var code = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("Ton code").font(.footnote).foregroundStyle(.secondary)
                Text(Me.format(code: model.identity?.code ?? ""))
                    .font(.system(.title3, design: .monospaced, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .foregroundStyle(.tint)
                TextField("Code de ton ami", text: $code).textInputAutocapitalization(.characters)
                Button("Inviter") {
                    Task {
                        // En cas d'erreur aussi : l'alerte s'affiche sur la liste.
                        _ = await model.invite(code: code)
                        dismiss()
                    }
                }
                .disabled(code.isEmpty)
            }
        }
    }
}
