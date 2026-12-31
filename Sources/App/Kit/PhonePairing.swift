import CoreImage.CIFilterBuiltins
import SwiftUI

enum QRPicture {
    /// One pixel for each square of the code. The view enlarges it without smoothing.
    static func make(_ message: Data) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = message
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}

/// The QR code with the time that is left. When it is over, the picture goes and a button makes a new one.
struct PairingPicture: View {
    let picture: CGImage
    let expires: Date
    let renew: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { time in
            let left = expires.timeIntervalSince(time.date)
            VStack(spacing: 10) {
                if left > 0 {
                    // White also in dark mode: cameras need the contrast and the empty edge.
                    Image(decorative: picture, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 260, height: 260).padding(18).background(.white, in: .rect(cornerRadius: 10))
                        .accessibilityElement().accessibilityLabel("QR code for the iPhone").accessibilityAddTraits(.isImage)
                    Text("Good for \(Duration.seconds(left.rounded(.up)).formatted(.time(pattern: .minuteSecond)))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("This code is no longer good.").frame(minHeight: 120)
                    Button("New Code", action: renew)
                }
            }
        }
    }
}

/// A question that only someone at the Mac can answer. Return doesn't say yes, so nobody does it by accident.
struct PhoneQuestion: View {
    let title: Text, detail: Text
    let yes: LocalizedStringKey
    let answer: (Bool) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone").font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            title.font(.headline)
            detail.foregroundStyle(.secondary)
            HStack {
                Button("Decline", role: .cancel) { answer(false) }.keyboardShortcut(.cancelAction)
                Button(yes) { answer(true) }.buttonStyle(.borderedProminent)
            }
        }
        .frame(minHeight: 160)
    }
}

struct PairPhoneSheet: View {
    let host: PhoneHost
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Pair an iPhone").font(.title2.bold())
            if let asking = host.asking {
                PhoneQuestion(title: Text("Pair with \(asking.name)?"),
                              detail: Text("Say yes only if this is the iPhone in your hand. It can then see open projects, send captures and approve jobs."),
                              yes: "Pair This iPhone") { host.decide(asking.id, $0) }
            } else if let name = host.justPaired {
                Label("\(name) is paired.", systemImage: "checkmark.circle").font(.headline).frame(minHeight: 120)
            } else if case .failed(let problem) = host.state {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled).frame(minHeight: 120)
            } else if let code = host.code {
                PairingPicture(picture: code.picture, expires: code.expires) { Task { await host.newCode() } }
                Text("Open Game Tools on the iPhone, choose Macs, then Pair, and point the camera at this code. Both must be on the same network.")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Getting ready…").frame(minHeight: 120)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(host.asking == nil ? .cancelAction : nil)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(20).frame(width: 420)
        .task { await host.newCode() }
        .onDisappear { host.endPairing() }
    }
}
