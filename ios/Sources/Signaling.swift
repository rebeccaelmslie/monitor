import Foundation

/// Introduces the two phones to each other through the public PeerJS server.
/// Only connection details pass through it. Sound and video never do.
@MainActor
final class Signaling {
    let id: String
    private let token = UUID().uuidString
    private var socket: URLSessionWebSocketTask?
    private var heartbeat: Timer?
    private var closed = false
    private(set) var isOpen = false

    var onOpen: (@MainActor () -> Void)?
    var onMessage: (@MainActor (_ type: String, _ from: String, _ payload: [String: Any]) -> Void)?

    init(id: String) { self.id = id }

    func connect() {
        guard !closed else { return }
        var url = URLComponents(string: "wss://0.peerjs.com/peerjs")!
        url.queryItems = [
            .init(name: "key", value: "peerjs"), .init(name: "id", value: id),
            .init(name: "token", value: token), .init(name: "version", value: "1.5.4")
        ]
        let task = URLSession.shared.webSocketTask(with: url.url!)
        socket = task
        task.resume()
        receive(on: task)
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.write(["type": "HEARTBEAT"]) }
        }
    }

    func send(_ type: String, to: String, payload: [String: Any]) {
        write(["type": type, "dst": to, "payload": payload])
    }

    func close() {
        closed = true
        isOpen = false
        heartbeat?.invalidate()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        if object["type"] as? String != "HEARTBEAT" { Trace.log("send \(object["type"] ?? "") \(text.count) bytes") }
        socket?.send(.string(text)) { if let e = $0 { Trace.log("send error \(e)") } }
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            var text: String?
            var failed = false
            switch result {
            case .success(.string(let s)): text = s
            case .success(.data(let d)): text = String(data: d, encoding: .utf8)
            case .success: break
            case .failure(let e): failed = true; Trace.log("socket failed: \(e)")
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.socket === task else { return }
                    if failed { self.retry() } else {
                        if let text { self.handle(text) }
                        if self.socket === task { self.receive(on: task) }
                    }
                }
            }
        }
    }

    private func retry() {
        isOpen = false
        heartbeat?.invalidate()
        socket?.cancel()
        socket = nil
        guard !closed else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.socket == nil else { return }
                self.connect()
            }
        }
    }

    private func handle(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return }
        Trace.log("got \(type) \(text.count) bytes")
        switch type {
        case "OPEN":
            isOpen = true
            onOpen?()
        case "ID-TAKEN", "ERROR", "INVALID-KEY":
            retry()   // the old connection usually clears within a minute
        default:
            onMessage?(type, object["src"] as? String ?? "", object["payload"] as? [String: Any] ?? [:])
        }
    }
}
