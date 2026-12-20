import SwiftUI
import CoreImage.CIFilterBuiltins

struct SettingsView: View {
    @Environment(TripStore.self) private var store
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var backups: [JSONObject] = []
    @State private var backupNote = "Loading…"
    @State private var restoreId: String?
    @State private var leaving = false
    @State private var showPass = false
    @State private var exportURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                if let link = store.trip.inviteLink {
                    Section {
                        ShareLink(item: link, subject: Text("Join \(store.tripInfo?.title ?? "our trip") on Trippy"), message: Text("Join \(store.tripInfo?.title ?? "our trip") on Trippy")) {
                            Label("Share the invite link", systemImage: "square.and.arrow.up")
                        }
                        if let qr = qrImage(link.absoluteString) {
                            HStack { Spacer(); Image(uiImage: qr).interpolation(.none).resizable().frame(width: 180, height: 180).accessibilityLabel("QR code of the invite link"); Spacer() }
                        }
                    } header: { Text("Invite people") } footer: {
                        Text("Anyone with this link can see and edit this trip. Share it only with people going. Someone next to you can scan the code with their camera.")
                    }
                } else {
                    Section {
                        Button("Change the passcode on this phone") { showPass = true }
                    } header: { Text("Shared trip") } footer: { Text("This shared trip uses a passcode: tell the others in person. New trips you start get their own invite link.") }
                }

                Section("Planner") {
                    LabeledContent("Answers with", value: OnDeviceAI.isAvailable ? "Apple Intelligence on this iPhone" : "Trippy's online AI")
                    if let why = OnDeviceAI.unavailableReason, !OnDeviceAI.isAvailable { Text(why).font(.caption).foregroundStyle(.secondary) }
                    LabeledContent("Places from", value: "Apple Maps")
                }

                Section {
                    if backups.isEmpty { Text(backupNote).foregroundStyle(.secondary) }
                    ForEach(backups.indices, id: \.self) { i in
                        let b = backups[i], id = b.str("id")
                        HStack {
                            VStack(alignment: .leading) {
                                Text(Day.ok(id) ? Day.fmt(id) : id.hasPrefix("before-restore") ? "Before a restore" : id).font(.subheadline.weight(.semibold))
                                Text("\(Int(b.num("records") ?? 0)) records").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { restoreId = id }.buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                } header: { Text("Daily backups") } footer: {
                    Text("The trip is saved automatically once a day and kept for 30 days. Restoring puts every place, plan and task back the way it was that day, for everyone.")
                }

                Section {
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("Save a copy of the trip", systemImage: "square.and.arrow.down") }
                    }
                    Button("Remove this trip from this phone", role: .destructive) { leaving = true }
                } footer: {
                    Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await loadBackups(); writeExport() }
            .confirmationDialog("Restore this backup?", isPresented: Binding(get: { restoreId != nil }, set: { if !$0 { restoreId = nil } }), titleVisibility: .visible) {
                Button("Restore this backup", role: .destructive) { if let id = restoreId { restore(id) } }
            } message: { Text("Everyone's plan goes back to this backup. Changes made since then are undone. The current state is saved first, so you can restore it again.") }
            .confirmationDialog("Remove this trip from this phone?", isPresented: $leaving, titleVisibility: .visible) {
                Button("Remove from this phone", role: .destructive) { let id = store.trip.id; dismiss(); app.leave(id) }
            } message: {
                Text(store.pendingCount > 0 ? "\(store.pendingCount) change\(store.pendingCount == 1 ? "" : "s") on this phone \(store.pendingCount == 1 ? "hasn't" : "haven't") synced yet and will be lost." : "The trip stays for everyone else. You can rejoin with the invite link.")
            }
            .sheet(isPresented: $showPass) { PasscodeView() }
        }
    }

    private func loadBackups() async {
        do {
            let out = try await store.api("backup", ["op": "list"])
            backups = (out["backups"]?.array ?? []).compactMap(\.object)
            backupNote = "No backups yet. The first one is made overnight."
        } catch {
            if let f = error as? API.Failure, case .passcode = f { backupNote = "Enter the passcode to see backups." } else { backupNote = "Backups need a connection." }
        }
    }

    private func restore(_ id: String) {
        Task {
            do {
                let out = try await store.api("backup", ["op": "restore", "id": .string(id)])
                await store.sync().value
                app.say("Restored \(Int(out["restored"]?.double ?? 0)) records.")
                await loadBackups()
            } catch { app.say("Restore failed. Try again in a minute.") }
        }
    }

    private func writeExport() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trip-backup-\(Day.today).json")
        if (try? store.exportJSON.write(to: url)) != nil { exportURL = url }
    }

    private func qrImage(_ s: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)), let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
