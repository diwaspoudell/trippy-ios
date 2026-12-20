import SwiftUI

struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @State private var showPass = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "map.fill")
                        .font(.system(.largeTitle)).imageScale(.large).foregroundStyle(.tint).symbolRenderingMode(.hierarchical)
                        .padding(.top, 40)
                    Text("Where to next?").font(.largeTitle.bold()).multilineTextAlignment(.center)
                    Text("Tell Trippy where you're going. It picks places to stay, see and eat with Apple Maps, and plans your days around them.")
                        .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    VStack(spacing: 12) {
                        Button { app.showSetup = true } label: { Label("Start a trip", systemImage: "plus").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                        Button { app.showJoin = true } label: { Label("Join a trip", systemImage: "person.2").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered).controlSize(.large)
                    }
                    .padding(.top, 8)
                    if !app.registry.trips.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your trips").font(.headline)
                            ForEach(app.registry.trips) { t in
                                Button { app.open(tripId: t.id) } label: {
                                    HStack { Text(t.title.isEmpty ? "Untitled trip" : t.title); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary) }
                                        .padding().background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain)
                            }
                        }.padding(.top)
                    }
                    Button("I have a trip passcode") { showPass = true }.font(.footnote).padding(.top)
                }
                .padding(24)
            }
            .sheet(isPresented: $showPass) { PasscodeView() }
        }
    }
}

/// Join with an invite link or code. The paste button reads the clipboard only when tapped,
/// so iOS doesn't ask for permission.
struct JoinView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Invite link or code", text: $code, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        if let s = strings.first { code = s; join() }
                    }
                } footer: {
                    Text("Paste the invite link someone in the group sent you. It ends with a code like ab12cd34-…")
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Join a trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Join") { join() }.disabled(code.isEmpty) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func join() {
        busy = true; error = ""
        Task {
            if let e = await app.join(code) { error = e } else { dismiss() }
            busy = false
        }
    }
}

/// The original shared trip uses one passcode for everyone.
struct PasscodeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var pass = ""
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passcode or invite link", text: $pass)
                        .textContentType(.password).textInputAutocapitalization(.never)
                } footer: { Text("Enter the trip passcode, or paste an invite link someone sent you.") }
                if let s = app.store, s.status == .passcode, case .locked(let m)? = s.authError {
                    Section { Text("Too many wrong passcodes from this network. Try again in \(m) minute\(m == 1 ? "" : "s").").foregroundStyle(.red) }
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("Open a trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { Button("Unlock") { unlock() }.disabled(pass.isEmpty) }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func unlock() {
        busy = true; error = ""
        Task {
            let e: String?
            if Invite.parse(pass) != nil { e = await app.join(pass) } else { e = await app.unlockShared(passcode: pass) }
            if let e { error = e } else { dismiss() }
            busy = false
        }
    }
}
