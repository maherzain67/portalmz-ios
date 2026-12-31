import SwiftUI

@main
struct PortalApp: App {
    @StateObject private var tracker = Tracker()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView()
                .environmentObject(tracker)
                .preferredColorScheme(.dark)
                .onOpenURL { if let pc = PC(url: $0) { tracker.pc = pc } }
        }
        .onChange(of: phase) { now in
            if now == .active { tracker.start() }
            if now == .background { tracker.stop() }
        }
    }
}

private let amber = Color(red: 1, green: 0.76, blue: 0.4)

struct MainView: View {
    @EnvironmentObject var tracker: Tracker
    @State private var typing = false
    @State private var dark = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if tracker.pc == nil { pairing } else { running }
            if dark {
                Color.black.ignoresSafeArea()
                    .overlay(alignment: .bottom) {
                        Circle().fill(good ? Color.green : .red).frame(width: 6, height: 6).padding(24)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { dark = false }
                    .accessibilityLabel("Dark screen. Tap to show PortalMZ.")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .statusBarHidden(dark)
        .persistentSystemOverlays(dark ? .hidden : .automatic)
        .sheet(isPresented: $typing) { TypeIn().environmentObject(tracker) }
    }

    private var good: Bool { tracker.connected && tracker.distance != nil }

    private var pairing: some View {
        VStack(spacing: 20) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 72)).foregroundStyle(amber)
            Text("Connect to your PC").font(.title.bold())
            Text("Start PortalMZ on the PC, then point the iPhone's Camera app at the code in the corner of the picture.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Type it in instead") { typing = true }.buttonStyle(.bordered).tint(amber)
        }
        .padding(32)
    }

    private var running: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                row(tracker.connected, tracker.connected ? "Connected to the PC" : tracker.wrongCode ? "Wrong code. Scan it again." : "Looking for the PC…")
                row(tracker.distance != nil, tracker.distance != nil ? "Sees your eyes" : "Cannot see your eyes")
            }
            view
            Text(tracker.distance.map { String(format: "%.2f m away", $0) } ?? "–")
                .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
            if let problem = tracker.problem {
                Text(problem).foregroundStyle(.red).multilineTextAlignment(.center)
            } else {
                Text("Stand the phone under the picture, screen towards you, and don't move it after calibrating. Press K on the PC to calibrate.")
                    .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Button("Change PC") { typing = true }
                Button("Dark screen") { dark = true }
            }
            .buttonStyle(.bordered).tint(amber)
        }
        .padding(28)
    }

    /// Where your face is in the camera's view, for aiming the phone
    private var view: some View {
        GeometryReader { g in
            ZStack {
                RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.35), lineWidth: 2)
                RoundedRectangle(cornerRadius: 10).stroke(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundStyle(.white.opacity(0.25))
                    .padding(g.size.width * 0.2)
                if tracker.distance != nil {
                    Circle().fill(amber).frame(width: 22, height: 22)
                        .position(x: min(1, max(0, tracker.spot.x)) * g.size.width, y: min(1, max(0, tracker.spot.y)) * g.size.height)
                }
            }
        }
        .aspectRatio(0.75, contentMode: .fit)
        .frame(maxHeight: 260)
        .accessibilityHidden(true)
    }

    private func row(_ ok: Bool, _ text: String) -> some View {
        Label(text, systemImage: ok ? "checkmark.circle.fill" : "circle.dotted")
            .foregroundStyle(ok ? .green : .orange)
            .font(.headline)
    }
}

struct TypeIn: View {
    @EnvironmentObject var tracker: Tracker
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Address, like 192.168.0.10", text: $host).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                TextField("6-digit code", text: $code).keyboardType(.numberPad)
            }
            .navigationTitle("Your PC")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { tracker.pc = PC(host: host, code: code); dismiss() }
                        .disabled(PC(host: host, code: code) == nil)
                }
            }
            .onAppear { host = tracker.pc?.host ?? ""; code = tracker.pc?.code ?? "" }
        }
    }
}
