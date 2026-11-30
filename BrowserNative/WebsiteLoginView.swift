import SwiftUI

@MainActor
struct WebsiteLoginView: View {
    @ObservedObject var vault: WebsiteLoginVault
    let initialSite: String?
    @State private var route: Route = .list
    @State private var site = ""
    @State private var username = ""
    @State private var password = ""
    @State private var deleteID: UUID?
    @State private var confirmDelete = false
    @State private var copied = false
    @State private var started = false

    private enum Route: Equatable {
        case list, editor, details(UUID)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let archive = vault.archive {
                    switch route {
                    case .list: list(archive)
                    case .editor: editor
                    case .details(let id):
                        if let login = archive.entries.first(where: { $0.id == id }) { details(login) }
                        else { list(archive) }
                    }
                } else {
                    Color(.systemBackground)
                }
            }
            .privacySensitive()
            .navigationTitle("Website passwords")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { clearEditor(); vault.close() }
                }
                if route != .list {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Back") { clearEditor(); route = .list }
                    }
                }
            }
            .alert("Could not update website passwords.", isPresented: $vault.showsError) { Button("OK", role: .cancel) {} }
            .alert("Delete this login?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    if let deleteID, vault.change({ $0.entries.removeAll { $0.id == deleteID } }) { route = .list }
                    deleteID = nil
                }
                Button("Cancel", role: .cancel) { deleteID = nil }
            }
            .onAppear {
                guard !started else { return }
                started = true
                if let initialSite, vault.archive?.savingEnabled == true {
                    site = initialSite
                    route = .editor
                }
            }
            .task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) }
                    catch { return }
                    vault.removeExpired()
                }
            }
        }
    }

    private func list(_ archive: WebsiteLoginArchive) -> some View {
        List {
            Section {
                Toggle("Save website passwords", isOn: Binding(get: { vault.archive?.savingEnabled == true },
                    set: { enabled in _ = vault.change { $0.savingEnabled = enabled } }))
                Picker("Delete passwords after", selection: Binding(get: { vault.archive?.retention ?? .forever },
                    set: { retention in _ = vault.change { $0.retention = retention } })) {
                    Text("Never").tag(WebsiteLoginRetention.forever)
                    Text("3 days").tag(WebsiteLoginRetention.threeDays)
                    Text("5 days").tag(WebsiteLoginRetention.fiveDays)
                    Text("14 days").tag(WebsiteLoginRetention.fourteenDays)
                }
            } footer: {
                Text("Passwords stay on this device. ATMA saves only the details you add here.")
            }
            Section("Saved logins") {
                if archive.entries.isEmpty { Text("No saved logins").foregroundStyle(.secondary) }
                ForEach(archive.entries.sorted(by: { $0.site < $1.site })) { login in
                    Button {
                        copied = false
                        route = .details(login.id)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(login.site)
                            Text(login.username).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if archive.savingEnabled {
                    Button("Add login", systemImage: "plus") {
                        site = initialSite ?? ""
                        route = .editor
                    }
                }
            }
        }
    }

    private var editor: some View {
        Form {
            Section {
                TextField("Website", text: $site)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text("Saving keeps these details on this device. Back discards them.")
            }
            Button("Save") {
                let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
                guard vault.change({ try $0.save(site: site, username: cleanUsername, password: password, now: Date()) }) else { return }
                clearEditor()
                route = .list
            }
            .disabled(WebsiteLogin.siteName(site) == nil || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
        }
    }

    private func details(_ login: WebsiteLogin) -> some View {
        Form {
            Section {
                LabeledContent("Website") { Text(login.site) }
                LabeledContent("First saved") { Text(login.firstSaved, format: .dateTime.day().month().year().hour().minute()) }
            }
            Section {
                copyRow("Username", value: login.username) { vault.copy(login.id, password: false) }
                copyRow("Password", value: login.password) { vault.copy(login.id, password: true) }
                if copied { Text("Copied for 1 minute").font(.footnote).foregroundStyle(.secondary) }
            }
            Button("Delete", role: .destructive) {
                deleteID = login.id
                confirmDelete = true
            }
        }
    }

    private func copyRow(_ label: LocalizedStringKey, value: String, copy: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(label).font(.footnote).foregroundStyle(.secondary)
                Text(value).privacySensitive()
            }
            Spacer()
            Button {
                copy()
                copied = true
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Copy"))
        }
    }

    private func clearEditor() { site = ""; username = ""; password = "" }
}
