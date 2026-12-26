import SwiftUI

struct SettingsView: View {
    let remote: Remote
    @Bindable var phone: Phone
    @State private var key = ""
    @State private var unpairing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Mac") {
                    if let mac = remote.mac {
                        LabeledContent("Paired Mac", value: mac)
                        LabeledContent("Unlock with Face ID", value: "Always")
                        if remote.stage == .ready {
                            Button("Lock Now") { remote.lock() }
                            Button("Stop Skydive", role: .destructive) { Task { await remote.stopSkydive() } }
                        }
                        Button("Unpair This iPhone", role: .destructive) { unpairing = true }
                    } else { LabeledContent("Paired Mac", value: "None") }
                }
                if !Helper.available {
                    Section("iPhone") { Text("iPhone control isn’t available in this version yet.").foregroundStyle(.secondary) }
                }
                if Helper.available { Section {
                    Toggle("Control This iPhone", isOn: Binding(get: { phone.on }, set: { wanted in Task { await phone.turn(on: wanted) } })).accessibilityIdentifier("control")
                    if phone.on {
                        NavigationLink("Apps It Can Use") { AppsView(phone: phone).covered() }
                        LabeledContent("Ask Before Risky Steps", value: "Always")
                        LabeledContent("Helper", value: helper)
                    }
                } header: { Text("iPhone") } footer: { Text("Screens of apps you allow are sent to Claude while it works. Passwords and codes are left out.") } }
                if Helper.available || phone.hasKey { Section {
                    Picker("Model", selection: $phone.model) { ForEach(Model.allCases, id: \.self) { Text($0.name) } }.disabled(phone.working)
                    if phone.hasKey {
                        LabeledContent("API Key", value: "Saved")
                        Button("Remove API Key", role: .destructive) { phone.removeKey() }
                    } else {
                        SecureField("API Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(save).accessibilityIdentifier("key")
                        Button("Save API Key", action: save).disabled(key.isEmpty)
                    }
                    Picker("Monthly Limit", selection: Binding(get: { phone.budget.limit / 1_000_000 }, set: { phone.limit($0) })) {
                        ForEach([1, 2, 5, 10, 20, 50], id: \.self) { Text("$\($0)") }
                    }
                    LabeledContent("Used This Month", value: (Double(phone.budget.used()) / 1_000_000).formatted(.currency(code: "USD")))
                } header: { Text("Assistant") } footer: { if let problem = phone.problem { Text(problem) } } }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Unpair this iPhone?", isPresented: $unpairing, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { Task { await remote.unpair() } }
            } message: { Text("You’ll need a new code from your Mac to connect again.") }
        }
        .tint(.blue)
        .onDisappear { key = "" }
    }
    private var helper: String {
        switch phone.helping { case .ready: "Connected"; case .unpaired: "Not Connected"; case .off: "Not Running"; case .unknown: "Checking" }
    }
    private func save() {
        phone.save(key: key)
        key = ""
    }
}

private struct AppsView: View {
    let phone: Phone
    private static let known = ["com.apple.Passbook", "com.apple.Passwords", "com.apple.Health", "com.yourcompany.PPClient", "net.kortina.labs.Venmo", "com.squareup.cash"]

    var body: some View {
        Form {
            Section {
                ForEach(phone.rules.always.sorted(), id: \.self) { Text(Apps.name($0)) }
                    .onDelete { rows in for row in rows { phone.forget(phone.rules.always.sorted()[row]) } }
                if phone.rules.always.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            } header: { Text("Always Allowed") } footer: { Text("Other apps ask the first time in each task. Swipe to remove one.") }
            Section {
                ForEach(Array(Set(Self.known).union(phone.wanted).union(phone.rules.unlocked)).sorted { Apps.name($0) < Apps.name($1) }, id: \.self) { app in
                    Toggle(Apps.name(app), isOn: Binding(get: { phone.rules.unlocked.contains(app) }, set: { wanted in Task { await phone.unlock(app, wanted) } }))
                }
            } header: { Text("Money, Passwords and Health") } footer: { Text("Off unless you turn them on with Face ID. Banking apps appear here after you first ask for them.") }
        }
        .navigationTitle("Apps It Can Use").navigationBarTitleDisplayMode(.inline)
    }
}
