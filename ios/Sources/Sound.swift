import AVFoundation
import UserNotifications
import UIKit
import WebRTC

/// Keeps audio running in the background, and makes the alarm heard.
@MainActor
final class Sound {
    private var keepAlive: AVAudioPlayer?
    private var siren: AVAudioPlayer?
    private var active = false

    /// Call-style audio, because it keeps running while the phone is locked or in other apps.
    func start(keepingAlive: Bool) {
        let config = RTCAudioSessionConfiguration.webRTC()
        config.category = AVAudioSession.Category.playAndRecord.rawValue
        config.mode = AVAudioSession.Mode.default.rawValue
        config.categoryOptions = [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP]
        RTCAudioSessionConfiguration.setWebRTC(config)
        let session = RTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.setConfiguration(config, active: !active)
        session.unlockForConfiguration()
        active = true
        if keepingAlive {
            // iPhones suspend an app that isn't playing anything, even if it's about to raise an alarm.
            keepAlive = try? AVAudioPlayer(data: Self.wav(seconds: 1) { _ in 0 })
            keepAlive?.numberOfLoops = -1
            keepAlive?.play()
        }
    }

    /// Restarts audio after a phone call or another app has taken it. Returns false while it's still taken.
    @discardableResult
    func recover() -> Bool {
        guard active, let keepAlive else { return true }
        if keepAlive.isPlaying { return true }
        try? AVAudioSession.sharedInstance().setActive(true)
        return keepAlive.play()
    }

    func stop() {
        keepAlive?.stop(); keepAlive = nil
        siren?.stop()
        guard active else { return }
        active = false
        let session = RTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.setActive(false)
        session.unlockForConfiguration()
    }

    func ring() {
        if siren == nil {
            siren = try? AVAudioPlayer(data: Self.wav(seconds: 1.2) { t in
                let part = t.truncatingRemainder(dividingBy: 0.4)
                let pitch = t < 0.4 ? 660.0 : t < 0.8 ? 880 : 1100
                return sin(2 * .pi * pitch * t) * min(1, part * 60) * max(0, 1 - part / 0.36) * 0.9
            })
        }
        siren?.currentTime = 0
        siren?.play()
    }

    private static func wav(seconds: Double, _ wave: (Double) -> Double) -> Data {
        let rate = 22050, n = Int(Double(rate) * seconds)
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: "RIFF".utf8); u32(36 + n * 2); d.append(contentsOf: "WAVEfmt ".utf8)
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: "data".utf8); u32(n * 2)
        for i in 0..<n {
            let s = Int16(wave(Double(i) / Double(rate)) * 32767)
            withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }
}

/// Lock screen alerts.
@MainActor
enum Notify {
    static func ask() {
        guard UserDefaults.standard.string(forKey: "autostart") == nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    static func show(_ text: String) { post(id: "alarm", text: text, after: nil) }

    /// Always booked a minute ahead while listening. If the app is ever stopped, nothing moves it, so it goes off.
    static func bookWatchdog() {
        post(id: "watchdog", text: "The monitor has stopped. Open the app to start listening again.", after: 60)
    }
    static func cancelWatchdog() { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["watchdog"]) }
    static func clearAlarm() { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["alarm"]) }

    private static func post(id: String, text: String, after: TimeInterval?) {
        let content = UNMutableNotificationContent()
        content.title = "Baby Monitor"
        content.body = text
        content.sound = .default
        let trigger = after.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
