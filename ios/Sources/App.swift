import SwiftUI
import WebRTC

@main
struct BabyMonitorApp: App {
    @StateObject private var monitor = Monitor()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Root().environmentObject(monitor).preferredColorScheme(.dark).tint(.coral)
                .onChange(of: phase) { p in if p == .background { monitor.leftScreen() } }
        }
    }
}

extension Color {
    static let night = Color(red: 0.114, green: 0.082, blue: 0.141)
    static let panel = Color(red: 0.173, green: 0.129, blue: 0.212)
    static let coral = Color(red: 1, green: 0.58, blue: 0.49)
    static let calm = Color(red: 0.647, green: 0.847, blue: 0.796)
    static let onCoral = Color(red: 0.165, green: 0.071, blue: 0.047)
}

struct Big: ButtonStyle {
    var strong = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 32).padding(.vertical, 10).padding(.horizontal, 12)
            .background(strong ? Color.coral : Color.panel, in: RoundedRectangle(cornerRadius: 14))
            .foregroundStyle(strong ? Color.onCoral : Color.white)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct Root: View {
    @EnvironmentObject var m: Monitor
    @State private var second: Monitor?
    var body: some View {
        ZStack {
            Color.night.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch m.role {
                    case .home: Home()
                    case .baby: BabyView()
                    case .parent: ParentView()
                    case .offeredBaby: OfferView()
                    }
                }
                .padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
        }
        .fontDesign(.rounded)
        #if DEBUG
        .task {   // used by the automatic two-phone test
            switch UserDefaults.standard.string(forKey: "autostart") {
            case "baby": m.startBaby()
            case "parent": m.startParent()
            case "both":   // both roles in one app, to test the connection on one simulated phone
                let other = Monitor()
                second = other
                m.startBaby()
                try? await Task.sleep(for: .seconds(10))
                other.startParent()
                try? await Task.sleep(for: .seconds(45))
                other.looking = true
                try? await Task.sleep(for: .seconds(5))
                Trace.log("closing baby")
                m.stop()
            default: break
            }
        }
        #endif
    }
}

struct StatusLine: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(m.healthy ? Color.calm : Color.coral).frame(width: 14, height: 14)
            Text(m.status).font(.headline)
        }
        if !m.problem.isEmpty { Text(m.problem).font(.subheadline).foregroundStyle(Color.coral) }
    }
}

struct SwapButton: View {
    @EnvironmentObject var m: Monitor
    @State private var asking = false
    var body: some View {
        Button("Swap phones") { asking = true }.buttonStyle(Big())
            .confirmationDialog("Swap phones?", isPresented: $asking, titleVisibility: .visible) {
                Button("Swap") { m.swap() }
            } message: { Text("Your baby isn’t being monitored until the parent’s phone says Connected.") }
    }
}

struct Home: View {
    @EnvironmentObject var m: Monitor
    @State private var typed = ""
    var body: some View {
        Text("Baby Monitor").font(.largeTitle.bold())
        Button { m.startBaby() } label: { VStack { Text("This is the baby’s phone").font(.title3.bold()); Text("Sends video and sound").font(.subheadline) }.padding(.vertical, 8) }
            .buttonStyle(Big())
        Button { m.startParent() } label: { VStack { Text("This is the parent’s phone").font(.title3.bold()); Text("Plays the sound and alerts you").font(.subheadline) }.padding(.vertical, 8) }
            .buttonStyle(Big()).disabled(!m.hasCode).opacity(m.hasCode ? 1 : 0.5)
        Text(m.hasCode ? "Paired with code \(m.prettyCode). Both phones need the same code." : "To listen on this phone, enter the code shown on the baby’s phone.")
            .font(.subheadline).foregroundStyle(.secondary)
        HStack {
            TextField("Pairing code", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled()
                .padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
            Button("Save") { m.code = Monitor.clean(typed); typed = "" }
                .buttonStyle(Big(strong: true)).frame(width: 100).disabled(Monitor.clean(typed).count != 10)
        }
        Text("This is a home-made convenience, not a safety or medical device. It can stop without warning. An adult must be close enough to reach the baby straight away.")
            .font(.subheadline).foregroundStyle(.secondary)
    }
}

struct BabyView: View {
    @EnvironmentObject var m: Monitor
    @State private var dark = false
    var body: some View {
        Text("Baby’s phone").font(.largeTitle.bold())
        StatusLine()
        if let camera = m.camera {
            Preview(session: camera.capturer.captureSession).aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxHeight: 420).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 20))
        }
        Text("Pairing code. Anyone who has it can watch and listen, so keep it private.").font(.subheadline).foregroundStyle(.secondary)
        Text(m.prettyCode).font(.title.bold()).textSelection(.enabled)
        ShareLink("Send code", item: "Baby Monitor code: \(m.prettyCode)").buttonStyle(Big(strong: true))
        HStack {
            Button("Switch camera") { m.camera?.flip() }.buttonStyle(Big())
            Button("Darken screen") { dark = true }.buttonStyle(Big())
        }
        HStack { SwapButton(); Button("Stop") { m.stop() }.buttonStyle(Big()) }
        Button("Make a new code") { m.newCode() }.font(.subheadline)
        Text("Keep it plugged in, with the phone and cable well out of baby’s reach. Leave this screen open for video. If the phone locks, only sound carries on.")
            .font(.subheadline).foregroundStyle(.secondary)
            .fullScreenCover(isPresented: $dark) {
                ZStack { Color.black.ignoresSafeArea(); Text("Monitor is on\nTap to show controls").multilineTextAlignment(.center).foregroundStyle(Color(white: 0.3)) }
                    .contentShape(Rectangle()).onTapGesture { dark = false }.statusBarHidden().persistentSystemOverlays(.hidden)
            }
    }
}

struct ParentView: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        StatusLine()
        if let alarm = m.alarm {
            VStack(spacing: 12) {
                Text(alarm.rawValue).font(.title2.bold()).foregroundStyle(Color.onCoral)
                Button("Got it") { m.acknowledge() }.buttonStyle(Big())
            }
            .padding(18).background(Color.coral, in: RoundedRectangle(cornerRadius: 20))
        }
        if m.quietPhone { Text("Your volume is low. You might not hear alarms.").foregroundStyle(Color.coral) }
        Button(m.looking ? "Hide video" : "Check video") { m.looking.toggle() }.buttonStyle(Big(strong: true))
        if m.looking, let track = m.picture {
            Video(track: track).aspectRatio(3 / 4, contentMode: .fit).frame(maxHeight: 480).frame(maxWidth: .infinity)
                .background(.black).clipShape(RoundedRectangle(cornerRadius: 20))
        }
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.panel)
                    Rectangle().fill(m.level > m.limit ? Color.coral : Color.calm).frame(width: g.size.width * m.level)
                    Rectangle().fill(.white).frame(width: 3).offset(x: g.size.width * m.limit)
                }
            }
            .frame(height: 22).clipShape(Capsule()).accessibilityLabel("Noise level \(Int(m.level * 100)) percent")
            Text("Alert when noise passes the white line")
            Slider(value: $m.limit, in: 0.1...0.95).accessibilityLabel("Noise alert level")
        }
        HStack {
            Button(m.muted ? "Unmute sound" : "Mute sound") { m.muted.toggle() }.buttonStyle(Big())
            Button("Test alarm") { m.testAlarm() }.buttonStyle(Big())
        }
        HStack { SwapButton(); Button("Stop") { m.stop() }.buttonStyle(Big()) }
        Text("You can lock this phone or use other apps. Don’t swipe the app closed. Muting the sound doesn’t mute alarms.")
            .font(.subheadline).foregroundStyle(.secondary)
        ForEach(m.entries) { e in
            Text("\(e.time.formatted(date: .omitted, time: .shortened))  \(e.text)").font(.subheadline)
            Divider()
        }
    }
}

struct OfferView: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        Text("Phones swapped").font(.largeTitle.bold())
        Text("The other phone is now the parent’s phone. Leave this one with the baby.")
        Button("Start baby’s phone") { m.startBaby() }.buttonStyle(Big(strong: true))
        Button("Stop") { m.stop() }.buttonStyle(Big())
        Text("Your baby isn’t being monitored until the parent’s phone says Connected.").font(.subheadline).foregroundStyle(.secondary)
    }
}

struct Preview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> RTCCameraPreviewView { let v = RTCCameraPreviewView(); v.captureSession = session; return v }
    func updateUIView(_ v: RTCCameraPreviewView, context: Context) { if v.captureSession !== session { v.captureSession = session } }
}

struct Video: UIViewRepresentable {
    let track: RTCVideoTrack
    final class Holder { var track: RTCVideoTrack? }
    func makeCoordinator() -> Holder { Holder() }
    func makeUIView(context: Context) -> RTCMTLVideoView {
        let v = RTCMTLVideoView(); v.videoContentMode = .scaleAspectFit
        track.add(v); context.coordinator.track = track
        return v
    }
    func updateUIView(_ v: RTCMTLVideoView, context: Context) {
        guard context.coordinator.track !== track else { return }
        context.coordinator.track?.remove(v); track.add(v); context.coordinator.track = track
    }
    static func dismantleUIView(_ v: RTCMTLVideoView, coordinator: Holder) { coordinator.track?.remove(v) }
}
