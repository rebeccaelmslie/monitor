import AVFoundation
import SwiftUI
import WebRTC

@MainActor
final class Monitor: ObservableObject {
    enum Role { case home, baby, parent, offeredBaby }
    enum Alarm: String {
        case noise = "Noise in the baby’s room"
        case lost = "Lost contact with the baby’s phone"
        case mic = "The baby’s phone stopped hearing"
        case interrupted = "Another app or a call has taken the sound"
    }
    struct Entry: Identifiable { let id = UUID(); let time = Date(); let text: String }

    @Published var role = Role.home
    @Published var status = "" { didSet { if status != oldValue { trace("status: " + status) } } }
    @Published var healthy = false
    @Published var problem = ""
    @Published var level = 0.0
    @Published var alarm: Alarm?
    @Published var entries: [Entry] = []
    @Published var looking = false { didSet { sendWish() } }
    @Published var muted = false { didSet { sound?.isEnabled = !muted } }
    @Published var quietPhone = false
    @Published private(set) var picture: RTCVideoTrack?
    @Published private(set) var camera: Camera?
    @Published var code: String { didSet { UserDefaults.standard.set(code, forKey: "code") } }
    @Published var limit: Double { didSet { UserDefaults.standard.set(limit, forKey: "limit") } }

    private let player = Sound()
    private var signaling: Signaling?
    private var timer: Timer?
    private var run = 0
    private let prefix = "home-baby-monitor-app-"

    // Baby's side
    private var parents: [String: Link] = [:]
    private var silentSince: Date?

    // Parent's side
    private var link: Link?
    private var sound: RTCAudioTrack?
    private var lastBeat = Date.distantPast
    private var lastDial = Date.distantPast
    private var lastWish = Date.distantPast
    private var lastWatchdog = Date.distantPast
    private var lastRing = Date.distantPast
    private var lastNotice = Date.distantPast
    private var lastLoud = Date.distantPast
    private var quietUntil = Date.distantPast
    private var micBadSince: Date?
    private var takenSince: Date?
    private var everConnected = false
    private var recent: [Bool] = []
    private var why = ""

    init() {
        code = UserDefaults.standard.string(forKey: "code") ?? ""
        limit = UserDefaults.standard.object(forKey: "limit") as? Double ?? 0.65
    }

    // MARK: Pairing code

    static func clean(_ s: String) -> String { String(s.uppercased().filter { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }) }
    var hasCode: Bool { code.count == 10 }
    var prettyCode: String {
        guard hasCode else { return code }
        let c = Array(code)
        return "\(String(c[0..<4]))-\(String(c[4..<8]))-\(String(c[8..<10]))"
    }
    func newCode() {
        code = String((0..<10).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".randomElement()! })
        if role == .baby { openBabySignaling() }
    }

    // MARK: Roles

    func startBaby() {
        stopEverything()
        run += 1
        let mine = run
        if !hasCode { newCode() }
        problem = ""; status = "Starting…"; healthy = false
        role = .baby
        Task {
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            let cam = await AVCaptureDevice.requestAccess(for: .video)
            guard mine == run else { return }
            guard mic else { problem = "Allow the microphone in Settings → Baby Monitor, then try again."; status = "No microphone"; return }
            if !cam { problem = "Allow the camera in Settings → Baby Monitor to send video. Sound still works." }
            UIApplication.shared.isIdleTimerDisabled = true
            player.start(keepingAlive: false)
            let c = Camera()
            if cam { c.start() }
            camera = c
            openBabySignaling()
            every(0.5) { [weak self] in self?.babyTick() }
        }
    }

    func startParent() {
        guard hasCode else { return }
        stopEverything()
        run += 1
        let mine = run
        problem = ""; status = "Connecting…"; healthy = false
        role = .parent
        Notify.ask()
        Task {
            // Call-style audio needs this permission even though the parent's phone sends nothing.
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard mine == run else { return }
            if !mic { problem = "Allow the microphone in Settings → Baby Monitor. It isn’t used to listen to you, but background sound may not work without it." }
            player.start(keepingAlive: true)
            lastBeat = Date()
            let s = Signaling(id: prefix + "parent-" + UUID().uuidString)
            signaling = s
            s.onOpen = { [weak self] in if self?.link?.isOpen != true { self?.dial() } }
            s.onMessage = { [weak self] type, _, payload in self?.parentHeard(type, payload) }
            s.connect()
            every(0.5) { [weak self] in self?.parentTick() }
        }
    }

    func stop() { stopEverything(); role = .home }

    private func stopEverything() {
        run += 1
        timer?.invalidate(); timer = nil
        signaling?.close(); signaling = nil
        parents.values.forEach { $0.close() }; parents = [:]
        camera?.stop(); camera = nil; silentSince = nil
        link?.close(); link = nil
        sound = nil; picture = nil
        if looking { looking = false }
        everConnected = false; why = ""; recent = []; level = 0
        micBadSince = nil; takenSince = nil; quietUntil = .distantPast
        calm()
        Notify.cancelWatchdog()
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Changes this phone's role and tells the other phone.
    func swap() {
        let becomingBaby = role == .parent
        if becomingBaby { link?.send(["swap": true]) } else { parents.values.forEach { $0.send(["swap": true]) } }
        timer?.invalidate()
        status = "Swapping…"; healthy = false
        let mine = run
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in   // let the message leave first
            MainActor.assumeIsolated {
                guard let self, self.run == mine else { return }
                if becomingBaby { self.startBaby() } else { self.startParent() }
            }
        }
    }

    private func every(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { work() } }
    }

    /// The PeerJS message format. The pairing service hangs up on anything else.
    private static func describe(_ kind: String, _ sdp: String, _ attempt: String) -> [String: Any] {
        ["sdp": ["type": kind, "sdp": sdp], "type": "media", "connectionId": attempt]
    }

    // MARK: Baby's phone

    private func openBabySignaling() {
        signaling?.close()
        parents.values.forEach { $0.close() }; parents = [:]
        let s = Signaling(id: prefix + code)
        signaling = s
        s.onMessage = { [weak self] type, from, payload in self?.babyHeard(type, from, payload) }
        s.connect()
    }

    private func babyHeard(_ type: String, _ from: String, _ payload: [String: Any]) {
        guard let attempt = payload["connectionId"] as? String, let camera else { return }
        switch type {
        case "OFFER":
            guard let sdp = (payload["sdp"] as? [String: Any])?["sdp"] as? String else { return }
            parents[from]?.close()
            let link = Link(attempt: attempt)
            parents[from] = link
            link.onCandidate = { [weak self] c in
                self?.signaling?.send("CANDIDATE", to: from, payload: ["type": "media", "connectionId": attempt, "candidate": c])
            }
            link.onMessage = { [weak self, weak link] m in
                if m["swap"] != nil { self?.startParent(); return }
                link?.wantsVideo = m["video"] as? Bool ?? false
            }
            Task {
                do {
                    let answer = try await link.answer(offer: sdp, audio: camera.audio, video: camera.video)
                    signaling?.send("ANSWER", to: from, payload: Self.describe("answer", answer, attempt))
                } catch { Trace.log("answer failed: \(error)") }
            }
        case "CANDIDATE":
            guard let link = parents[from], link.attempt == attempt, let c = payload["candidate"] as? [String: Any] else { return }
            link.add(candidate: c)
        default: break
        }
    }

    private func babyTick() {
        guard let camera else { return }
        let inFront = UIApplication.shared.applicationState != .background
        for (id, link) in parents {
            if Date().timeIntervalSince(link.lastHeard) > 25 { link.close(); parents[id] = nil; continue }
            guard link.isOpen else { continue }
            let want = link.wantsVideo ? camera.video : nil
            if link.videoSender?.track?.trackId != want?.trackId {
                link.videoSender?.track = want
                if want != nil, let sender = link.videoSender {
                    let p = sender.parameters
                    p.encodings.first?.maxBitrateBps = 800_000   // about 350 MB an hour at most
                    sender.parameters = p
                }
            }
            link.pc.statistics { [weak self, weak link] report in
                let mic = report.statistics.values.first { $0.type == "media-source" && $0.values["kind"] as? String == "audio" }
                let energy = (mic?.values["totalAudioEnergy"] as? NSNumber)?.doubleValue
                let seconds = (mic?.values["totalSamplesDuration"] as? NSNumber)?.doubleValue
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let link else { return }
                        self.report(link, energy, seconds, camera: inFront)
                    }
                }
            }
        }
        let n = parents.values.filter(\.isOpen).count
        if let silentSince, Date().timeIntervalSince(silentSince) > 6 {
            status = "Microphone isn’t working. Stop and start again"; healthy = false
        } else if n > 0 {
            status = n == 1 ? "On. 1 phone is connected" : "On. \(n) phones are connected"; healthy = true
        } else {
            status = signaling?.isOpen == true ? "Ready. Waiting for the parent’s phone" : "Connecting to the internet for pairing…"
            healthy = false; silentSince = nil
        }
    }

    /// Works out the loudness since the last report and sends it to the parent.
    private func report(_ link: Link, _ energy: Double?, _ seconds: Double?, camera: Bool) {
        guard role == .baby else { return }
        var power = 0.0
        if let energy, let seconds {
            if let last = link.energy, seconds > last.1 { power = max(0, (energy - last.0) / (seconds - last.1)) }
            link.energy = (energy, seconds)
        }
        // A working microphone is never perfectly silent.
        if power > 0 { silentSince = nil } else if silentSince == nil { silentSince = Date() }
        let hears = silentSince.map { Date().timeIntervalSince($0) < 6 } ?? true
        let db = 10 * log10(power + 1e-12)
        link.send(["level": max(0, min(1, (db + 75) / 65)), "mic": hears, "camera": camera])
    }

    // MARK: Parent's phone

    private func dial() {
        guard let signaling, signaling.isOpen else { return }
        lastDial = Date()
        if let link, link.reachedOtherPhone, !link.isOpen { why = "blocked" }
        link?.close()
        let attempt = "mc_" + UUID().uuidString.lowercased(), baby = prefix + code
        let l = Link(attempt: attempt)
        link = l
        l.onCandidate = { [weak self] c in
            self?.signaling?.send("CANDIDATE", to: baby, payload: ["type": "media", "connectionId": attempt, "candidate": c])
        }
        l.onMessage = { [weak self] m in self?.beat(m) }
        Task {
            do {
                let o = try await l.offer()
                guard link === l else { Trace.log("offer dropped"); return }
                sound = o.audio; sound?.isEnabled = !muted
                picture = o.video
                self.signaling?.send("OFFER", to: baby, payload: Self.describe("offer", o.sdp, attempt))
            } catch { Trace.log("offer failed: \(error)") }
        }
    }

    private func parentHeard(_ type: String, _ payload: [String: Any]) {
        if type == "EXPIRE" { if link?.reachedOtherPhone != true { why = "missing" }; return }
        guard let link, payload["connectionId"] as? String == link.attempt else { return }
        if type == "ANSWER", let sdp = (payload["sdp"] as? [String: Any])?["sdp"] as? String { Task { do { try await link.accept(answer: sdp) } catch { Trace.log("accept failed: \(error)") } } }
        if type == "CANDIDATE", let c = payload["candidate"] as? [String: Any] { link.add(candidate: c) }
    }

    private func beat(_ m: [String: Any]) {
        if m["swap"] != nil {
            stopEverything()
            role = .offeredBaby
            player.ring()
            Notify.show("The other phone is now the parent’s phone. Open the app to start this one as the baby’s phone.")
            return
        }
        guard let loudness = (m["level"] as? NSNumber)?.doubleValue else { return }
        let now = Date(), mic = m["mic"] as? Bool ?? true, cam = m["camera"] as? Bool ?? true
        if !everConnected || alarm == .lost { note("Connected"); if alarm == .lost { calm() } }
        everConnected = true; lastBeat = now; why = ""
        level = loudness

        if mic { micBadSince = nil; if alarm == .mic { calm() } }
        else { micBadSince = micBadSince ?? now; if now.timeIntervalSince(micBadSince!) > 5 { raise(.mic) } }

        status = !mic ? "No sound from the baby’s phone" : !cam ? "Sound only. The baby’s phone is locked or in another app" : "Connected"
        healthy = mic
        let loud = loudness > limit
        recent.append(loud); if recent.count > 4 { recent.removeFirst() }
        if loud { lastLoud = now }
        // Half of the last two seconds must be loud, so one bump is ignored.
        if recent.filter({ $0 }).count >= 2 { raise(.noise) }
        if alarm == .noise, now.timeIntervalSince(lastLoud) > 20 { calm() }
    }

    private func parentTick() {
        let now = Date()
        if now.timeIntervalSince(lastWatchdog) > 15 { lastWatchdog = now; Notify.bookWatchdog() }
        if now.timeIntervalSince(lastWish) > 3 { sendWish() }

        // Has a call or another app taken the sound?
        if player.recover() { takenSince = nil; if alarm == .interrupted { calm() } }
        else { takenSince = takenSince ?? now; if now.timeIntervalSince(takenSince!) > 3 { raise(.interrupted) } }
        quietPhone = AVAudioSession.sharedInstance().outputVolume < 0.3

        let gap = now.timeIntervalSince(lastBeat)
        if gap > 3 {
            level = 0; recent = []; healthy = false
            switch why {
            case "missing": status = "Baby’s phone isn’t ready. Start it there"
            case "blocked": status = "Found the baby’s phone, but the networks are blocking it"
            default: status = everConnected ? "Connection lost. Trying again…" : "Looking for the baby’s phone…"
            }
            if everConnected, gap > 10 { raise(.lost) }
            if gap > 6, now.timeIntervalSince(lastDial) > 15 { dial() }
        }
        if let alarm {
            if now.timeIntervalSince(lastRing) > 4 { lastRing = now; player.ring() }
            if now.timeIntervalSince(lastNotice) > 20, UIApplication.shared.applicationState != .active {
                lastNotice = now; Notify.show(alarm.rawValue)
            }
        }
    }

    private func sendWish() { lastWish = Date(); link?.send(["video": looking]) }

    private func raise(_ kind: Alarm) {
        guard alarm != kind, !(alarm != nil && kind == .noise), Date() > quietUntil else { return }
        alarm = kind
        note(kind.rawValue)
        lastRing = .distantPast; lastNotice = .distantPast
    }
    private func calm() { alarm = nil; Notify.clearAlarm() }
    func acknowledge() { calm(); recent = []; quietUntil = Date().addingTimeInterval(60); note("Alarms paused for 1 minute") }
    func testAlarm() { player.ring() }
    private func trace(_ text: String) { Trace.log("\(role) \(text) level=\(String(format: "%.2f", level))") }
    private func note(_ text: String) { trace("note: " + text); entries.insert(Entry(text: text), at: 0); if entries.count > 40 { entries.removeLast() } }

    /// Video stops when the app leaves the screen. Sound carries on.
    func leftScreen() { if role == .parent, looking { looking = false } }
}

/// Notes written only during the automatic tests.
enum Trace {
    static let on = UserDefaults.standard.string(forKey: "autostart") != nil
    private static let queue = DispatchQueue(label: "trace")
    static func log(_ text: String) {
        #if DEBUG
        guard on else { return }
        let line = Date().formatted(date: .omitted, time: .standard) + " " + text + "\n"
        queue.async {
            let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("trace.txt")
            if let h = try? FileHandle(forWritingTo: file) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: file) }
        }
        #endif
    }
}
