import SwiftUI

struct OnboardingView: View {
    let model: AppModel
    @State private var name = ""
    @State private var emoji = Avatar.choices[0]
    @State private var isWorking = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text(emoji).font(.system(size: 90)).padding(.top, 40)
                VStack(spacing: 8) {
                    Text("Bienvenue sur Talkie").font(.largeTitle.bold())
                    Text("Maintiens, parle, relâche. Tes proches t'entendent, au poignet ou sur l'iPhone.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                TextField("Ton prénom", text: $name)
                    .textContentType(.givenName)
                    .font(.title3)
                    .padding()
                    .background(.quaternary, in: .rect(cornerRadius: 14))
                AvatarPicker(selection: $emoji)
                Button {
                    isWorking = true
                    Task {
                        if await model.signUp(name: name, emoji: emoji) { await Services.shared.requestPermissions()
                            if !Services.shared.isDemo { AutoListen.shared.appBecameActive() }
                        }
                        isWorking = false
                    }
                } label: {
                    Text("Commencer").font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity).padding(8)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || name.trimmingCharacters(in: .whitespaces).isEmpty)
                if Services.shared.isDemo {
                    Text("Mode démo : aucun serveur configuré.").font(.footnote).foregroundStyle(.orange)
                }
            }
            .padding(24)
        }
    }
}

private struct AvatarPicker: View {
    @Binding var selection: String

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(), count: 8)) {
            ForEach(Avatar.choices, id: \.self) { choice in
                Button { selection = choice } label: {
                    Text(choice)
                        .font(.title)
                        .padding(4)
                        .background(selection == choice ? Color.accentColor.opacity(0.5) : .clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == choice ? .isSelected : [])
            }
        }
    }
}

struct FriendListView: View {
    @Bindable var model: AppModel
    @State private var isAdding = false
    @State private var isShowingSettings = false
    @Bindable private var autoListen = AutoListen.shared

    var body: some View {
        NavigationStack {
            List {
                if let me = model.me {
                    Toggle(isOn: Binding(
                        get: { me.available },
                        set: { value in Task { await model.update(available: value) } }
                    )) {
                        Text("Disponible").font(.headline)
                        Text(me.available ? "Tes proches peuvent te parler" : "Personne ne peut te joindre")
                    }
                    .tint(.accentColor)
                    if !Services.shared.isDemo {
                        NavigationLink { ListenModeView() } label: {
                            VStack(alignment: .leading) {
                                Text("Quand Talkie est fermé").font(.headline)
                                Text(autoListen.mode?.title ?? "À choisir").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if model.isOffline { Label("Pas de connexion", systemImage: "wifi.slash").foregroundStyle(.orange) }
                section("Demandes", .incoming)
                section("Amis", .friend)
                section("Invitations envoyées", .invited)
            }
            .overlay {
                if !model.hasLoaded, !model.isOffline {
                    ProgressView()
                } else if model.hasLoaded, model.friends.isEmpty {
                    ContentUnavailableView {
                        Label("Personne à qui parler", systemImage: "person.2.wave.2")
                    } description: {
                        Text("Partage ton code, ou entre celui d'un proche.")
                    } actions: {
                        Button("Ajouter un proche") { isAdding = true }
                    }
                }
            }
            .refreshable { await model.refresh() }
            .navigationTitle("Talkie")
            .navigationDestination(item: $model.openFriendID) { TalkView(model: model, friendID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Réglages", systemImage: "gearshape") { isShowingSettings = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Ajouter", systemImage: "plus") { isAdding = true }
                }
            }
            .alert("Entendre tes proches à tout moment ?", isPresented: $autoListen.isOffering) {
                ForEach(ListenMode.allCases) { mode in
                    Button(mode.title) { autoListen.set(mode) }
                }
            } message: {
                Text("« En direct » : leur voix sort tout de suite, mais une icône reste affichée en haut de l'écran. "
                    + "« Voix dans la notification » : elle sort quand ils ont fini, sans icône. "
                    + "Tu peux changer d'avis avec « Quand Talkie est fermé ».")
            }
            .sheet(isPresented: $isAdding) { AddFriendView(model: model) }
            .sheet(isPresented: $isShowingSettings) { SettingsView(model: model) }
        }
    }

    @ViewBuilder private func section(_ title: String, _ status: Friend.Status) -> some View {
        let friends = model.friends.filter { $0.status == status }
        if !friends.isEmpty {
            Section(title) {
                ForEach(friends) { friend in
                    FriendRow(model: model, friend: friend)
                        .swipeActions {
                            Button("Retirer", systemImage: "trash", role: .destructive) {
                                Task { await model.remove(friend) }
                            }
                        }
                }
            }
        }
    }
}

private struct FriendRow: View {
    let model: AppModel
    let friend: Friend

    var body: some View {
        HStack(spacing: 14) {
            Text(friend.emoji).font(.largeTitle)
            VStack(alignment: .leading) {
                Text(friend.name).font(.headline)
                if friend.status == .friend {
                    Text(friend.available ? "Disponible" : "Absent")
                        .font(.subheadline)
                        .foregroundStyle(friend.available ? .green : .secondary)
                }
            }
            Spacer()
            switch friend.status {
            case .friend:
                let count = model.waitingCount(from: friend.id)
                if count > 0 {
                    Text("\(count)").font(.footnote.bold()).foregroundStyle(.white)
                        .padding(8).background(.red, in: Circle())
                }
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            case .incoming:
                Button("Accepter") { Task { await model.accept(friend) } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            case .invited:
                Text("En attente").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if friend.status == .friend { model.openFriendID = friend.id } }
        .accessibilityElement(children: friend.status == .incoming ? .contain : .combine)
        .accessibilityAddTraits(friend.status == .friend ? .isButton : [])
    }
}

private struct TalkView: View {
    let model: AppModel
    let friendID: String

    var body: some View {
        if let friend = model.friend(friendID) {
            VStack(spacing: 32) {
                Spacer()
                Text(friend.emoji).font(.system(size: 80))
                TalkButton(model: model, friend: friend).frame(maxWidth: 260, maxHeight: 260)
                TalkStatus(model: model, friend: friend).font(.body)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle(friend.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct AddFriendView: View {
    let model: AppModel
    @State private var code = ""
    @State private var isWorking = false
    @Environment(\.dismiss) private var dismiss

    private var myCode: String { Me.format(code: model.identity?.code ?? "") }

    var body: some View {
        NavigationStack {
            Form {
                Section("Ton code") {
                    Text(myCode)
                        .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .textSelection(.enabled)
                    ShareLink(item: "Rejoins-moi sur Talkie ! Mon code : \(myCode)") {
                        Label("Partager mon code", systemImage: "square.and.arrow.up")
                    }
                }
                Section("Le code d'un proche") {
                    TextField("ABCD-EFGH", text: $code)
                        .font(.system(.title2, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button("Inviter") {
                        isWorking = true
                        Task {
                            if await model.invite(code: code) { dismiss() }
                            isWorking = false
                        }
                    }
                    .disabled(isWorking || code.isEmpty)
                }
            }
            .navigationTitle("Ajouter un proche")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Fermer") { dismiss() } }
            .noticeAlert(model)
        }
    }
}

private struct SettingsView: View {
    let model: AppModel
    @State private var name: String
    @State private var emoji: String
    @State private var isConfirmingDelete = false
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel) {
        self.model = model
        _name = State(initialValue: model.me?.name ?? "")
        _emoji = State(initialValue: model.me?.emoji ?? Avatar.choices[0])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Mon profil") {
                    TextField("Prénom", text: $name)
                    AvatarPicker(selection: $emoji)
                }
                if !Services.shared.isDemo {
                    NavigationLink("Diagnostic de l'écoute") { JournalView() }
                }
                Section {
                    Button("Supprimer mon compte", role: .destructive) { isConfirmingDelete = true }
                } footer: {
                    Text("Tes messages sont chiffrés de bout en bout, puis effacés du serveur dès l'écoute, "
                        + "ou le lendemain s'ils ne sont pas écoutés.")
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        Task { await model.update(name: name, emoji: emoji) }
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Supprimer ton compte et tous tes contacts Talkie ?",
                                isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    dismiss()
                    HomeListening.shared.forget()
                    AutoListen.shared.set(.simple)
                    Task { await model.deleteAccount() }
                }
            }
        }
    }
}

private struct ListenModeView: View {
    private let autoListen = AutoListen.shared

    var body: some View {
        List {
            Section {
                ForEach(ListenMode.allCases) { mode in
                    Button { autoListen.set(mode) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode.title).font(.headline)
                                Text(mode.explanation).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                .opacity(autoListen.mode == mode ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(autoListen.mode == mode ? .isSelected : [])
                }
            } footer: {
                Text("Quand Talkie est ouvert, la voix sort toujours en direct.")
            }
            HomeSection()
        }
        .navigationTitle("Quand Talkie est fermé")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Change de mode tout seul en arrivant à la maison et en partant.
private struct HomeSection: View {
    private let home = HomeListening.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            if home.place != nil {
                Label("Automatique à la maison", systemImage: "house.fill")
            }
            Button(home.place == nil ? "Je suis à la maison" : "Changer : ma maison est ici") { home.setHere() }
                .disabled(home.isLocating)
            if home.isLocating { ProgressView() }
            if let problem = home.problem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
                Button("Ouvrir les réglages") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if home.place != nil {
                Button("Ne plus changer tout seul", role: .destructive) { home.forget() }
            }
        } header: {
            Text("À la maison")
        } footer: {
            Text("En arrivant, l'iPhone passe en « Voix dans la notification » et la montre te propose de rester à l'écoute. "
                + "En partant, il repasse en « Notification simple ». Le mode « En direct » n'est jamais modifié. "
                + "L'adresse reste sur ton iPhone et ta montre.")
        }
    }
}

private struct JournalView: View {
    private let autoListen = AutoListen.shared
    private let notifications = AppGroup.journal

    var body: some View {
        List {
            LabeledContent("Mode choisi", value: autoListen.mode?.title ?? "Aucun")
            LabeledContent("Écoute en direct", value: autoListen.isOn ? "Active" : "Inactive")
            section("App et direct", autoListen.journal)
            section("Voix dans la notification", notifications)
        }
        .navigationTitle("Diagnostic")
        .toolbar {
            ShareLink(item: (["Mode : \(autoListen.mode?.title ?? "aucun")"] + autoListen.journal
                + ["— Voix dans la notification —"] + notifications).joined(separator: "\n"))
        }
    }

    private func section(_ title: String, _ events: [String]) -> some View {
        Section(title) {
            ForEach(Array(events.reversed().enumerated()), id: \.offset) { Text($1).font(.footnote) }
        }
    }
}
