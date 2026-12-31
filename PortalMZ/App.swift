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

let amber = Color(red: 1, green: 0.76, blue: 0.4)

struct MainView: View {
    @EnvironmentObject var tracker: Tracker
    @State private var typing = false
    @State private var dark = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if tracker.pc == nil { pairing } else if tracker.mode == .film { FilmView(typing: $typing) } else { running }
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
            ModePicker()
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

struct ModePicker: View {
    @EnvironmentObject var tracker: Tracker
    var body: some View {
        Picker("Mode", selection: $tracker.mode) {
            ForEach(Mode.allCases, id: \.self) { Text($0.name) }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 240)
        .disabled(tracker.recordingSince != nil)
    }
}

struct FilmView: View {
    @EnvironmentObject var tracker: Tracker
    @Binding var typing: Bool
    private let corners = ["top left", "top right", "bottom right", "bottom left"]

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                ModePicker()
                Spacer()
                Menu {
                    Picker("Filter", selection: $tracker.look) {
                        ForEach(Look.allCases, id: \.self) { Text($0.name) }
                    }
                } label: {
                    Label(tracker.look.name, systemImage: "camera.filters").font(.subheadline.weight(.semibold))
                }
                .tint(amber)
            }
            ZStack {
                PreviewView(preview: tracker.preview)
                if tracker.target < 4 { cross }
                VStack {
                    banner
                    Spacer()
                    if let since = tracker.recordingSince {
                        Label { Text(since, style: .timer).monospacedDigit() } icon: { Image(systemName: "circle.fill").foregroundStyle(.red) }
                            .padding(8).background(.black.opacity(0.6), in: Capsule())
                    }
                }
                .padding(10)
            }
            .aspectRatio(9.0 / 16, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            controls.frame(height: 76)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var cross: some View {
        GeometryReader { g in
            ZStack {
                Circle().stroke(amber, lineWidth: 2).frame(width: 44, height: 44)
                Rectangle().fill(amber).frame(width: 1.5, height: 70)
                Rectangle().fill(amber).frame(width: 70, height: 1.5)
            }
            .shadow(color: .black, radius: 2)
            .position(x: tracker.spot.x * g.size.width, y: tracker.spot.y * g.size.height)
        }
        .accessibilityHidden(true)
    }

    private var message: (String, Color) {
        if let p = tracker.problem { return (p, .red) }
        if !tracker.connected { return (tracker.wrongCode ? "Wrong code. Scan it again." : "Looking for the PC…", .orange) }
        if let n = tracker.note { return (n, amber) }
        if let h = tracker.hint { return (h, .orange) }
        if tracker.target < 4 { return ("Aim the cross at the bright target, \(corners[tracker.target]), and tap Mark", .white) }
        return (tracker.size ?? "Measuring…", .green)
    }

    private var banner: some View {
        Text(message.0).foregroundStyle(message.1)
            .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var controls: some View {
        if tracker.target < 4 {
            HStack(spacing: 14) {
                Button("Change PC") { typing = true }.buttonStyle(.bordered)
                Button { tracker.mark() } label: {
                    Text("Mark \(tracker.target + 1) of 4").font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!tracker.connected || tracker.distance == nil)
                if tracker.target > 0 { Button("Restart") { tracker.startOver() }.buttonStyle(.bordered) }
            }
            .tint(amber)
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 14) {
                    Button { tracker.lockLight(!tracker.lightLocked) } label: {
                        Label(tracker.lightLocked ? "Light locked" : "Auto light", systemImage: tracker.lightLocked ? "lock.fill" : "sun.max.fill")
                    }
                    Button { tracker.steadyOn.toggle() } label: {
                        Label(tracker.steadyOn ? "Steady on" : "Steady off", systemImage: tracker.steadyOn ? "checkmark.circle.fill" : "circle")
                    }
                    .disabled(tracker.recordingSince != nil)
                }
                .font(.footnote).labelStyle(.titleAndIcon)
                .frame(maxWidth: .infinity)
                Button { tracker.record(tracker.recordingSince == nil) } label: {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 4).frame(width: 68, height: 68)
                        RoundedRectangle(cornerRadius: tracker.recordingSince == nil ? 28 : 7).fill(.red)
                            .frame(width: tracker.recordingSince == nil ? 56 : 30, height: tracker.recordingSince == nil ? 56 : 30)
                    }
                }
                .accessibilityLabel(tracker.recordingSince == nil ? "Record" : "Stop recording")
                .disabled(tracker.size == nil)
                Button("Mark again") { tracker.startOver() }
                    .font(.footnote).frame(maxWidth: .infinity)
                    .disabled(tracker.recordingSince != nil)
            }
            .tint(amber)
        }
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
