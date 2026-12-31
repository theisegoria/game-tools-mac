import SwiftUI

/// Settings, iPhone: whether paired phones may connect, which ones there are, and the way in for the studios' older iPhone apps.
struct PhonePage: View {
    let host: PhoneHost
    @State private var isPairing = false
    @State private var receiver: StudioReceiver?
    @State private var leaving: PhoneHost.Phone?
    @State private var asksReset = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { host.isAllowed }, set: { host.allow($0) })) {
                    Text("Allow paired iPhones")
                    Text("An iPhone you paired can see the open projects, send captures, and approve or stop jobs. Every approval needs Face ID or the passcode.")
                }
                switch host.state {
                case .off, .listening: EmptyView()
                case .starting: ProgressView("Getting ready…").controlSize(.small)
                case .failed(let problem):
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                    HStack {
                        Button("Try Again") { host.allow(true) }
                        Button("Reset Pairing…") { asksReset = true }
                    }
                }
                if let problem = host.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                    Button("Reset Pairing…") { asksReset = true }
                }
            } footer: {
                Text("Works only on the same network and while Game Tools is open. Nothing goes over the internet. While this is on, others on the network can see the name of this Mac.")
            }
            Section("Paired iPhones") {
                if host.phones.isEmpty { Text("No iPhone is paired.").foregroundStyle(.secondary) }
                ForEach(host.phones) { phone in
                    LabeledContent {
                        Button("Remove…") { leaving = phone }.accessibilityLabel("Remove \(phone.name)")
                    } label: {
                        Text(verbatim: phone.name)
                        if phone.isConnected {
                            Text("Connected now")
                        } else if let seen = phone.lastSeen {
                            Text("Last seen \(seen.formatted(date: .abbreviated, time: .shortened))")
                        } else {
                            Text("Paired \(phone.pairedAt.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
                Button("Pair an iPhone…") { isPairing = true }.disabled(!host.isAllowed)
            }
            Section {
                Button("Receive from a Studio App…") { receiver = StudioReceiver(phones: host) }
                if host.hasLeftovers {
                    LabeledContent("Some captures were not imported. They are kept.") { Button("Show in Finder") { host.showLeftovers() } }
                }
            } header: { Text("Studio apps") } footer: {
                Text("For Ground Scan, Light Reference, Face Capture and Motion Capture. It listens only while its window is open.")
            }
        }
        .formStyle(.grouped)
        .task { await host.showPhones() }
        .sheet(isPresented: $isPairing) { PairPhoneSheet(host: host) }
        .sheet(isPresented: Binding(get: { receiver != nil }, set: { if !$0 { receiver = nil } })) {
            if let receiver { StudioReceiveSheet(receiver: receiver) }
        }
        .confirmationDialog("Remove \(leaving?.name ?? "")?", isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }), presenting: leaving) { phone in
            Button("Remove", role: .destructive) { Task { await host.remove(phone) } }
        } message: { _ in Text("It is disconnected at once and must be paired again to come back.") }
        .confirmationDialog("Reset pairing?", isPresented: $asksReset) {
            Button("Reset Pairing", role: .destructive) { host.resetPairing() }
        } message: { Text("This Mac gets a new certificate, and every iPhone must be paired again.") }
    }
}
