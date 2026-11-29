import Foundation
import Observation
import os

/// The server's live wall state and its actions (`api/README.md`). The server owns what each
/// slot plays; tile N always plays slot N.
@MainActor
@Observable
public final class WallClient {
    /// The newest state from the server, or nil before the first event.
    public private(set) var state: WallState?
    /// The text of the last failed action, for an alert; the alert clears it.
    public var actionError: String?

    @ObservationIgnored private var base: URL
    @ObservationIgnored private var events: Task<Void, Never>?
    private static let log = Logger(subsystem: "net.et42.quad", category: "state")

    public init(base: URL) {
        self.base = base
    }

    /// Follows another server: the old stream stops, the state clears, and the new one connects.
    public func setBase(_ url: URL) {
        guard url != base else { return }
        base = url
        state = nil
        let running = events != nil
        events?.cancel()
        events = nil
        if running { start() }
    }

    /// Follows `/api/events`, connecting again 2 s after the stream stops.
    public func start() {
        guard events == nil else { return }
        events = Task {
            while !Task.isCancelled {
                await listen()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func listen() async {
        // a request with no Origin or Sec-Fetch-Site header needs no page token
        var req = URLRequest(url: ServerURL.api(base, "api/events"))
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                Self.log.notice("events status \(code)")
                return
            }
            // each event is one data line holding the full state; keepalives start with ":"
            for try await line in bytes.lines where line.hasPrefix("data:") {
                // a stream from the server before a change mustn't overwrite the new one's state
                guard !Task.isCancelled else { break }
                do {
                    state = try WallState.decode(Data(line.dropFirst(5).utf8))
                } catch {
                    Self.log.error("events: state did not decode: \(error, privacy: .public)")
                }
            }
            Self.log.notice("events stream ended")
        } catch {
            Self.log.notice("events stopped: \(error, privacy: .public)")
        }
    }

    private struct Failure: Decodable { let error: String }

    /// Posts `action` to `/api/actions`; a failure sets `actionError`.
    public func send(_ action: WallState.Action) {
        var req = URLRequest(url: ServerURL.api(base, "api/actions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = action.body
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 {
                    // an undecodable success still changed the wall; the next event brings it
                    if let s = try? WallState.decode(data) { state = s }
                    return
                }
                actionError = (try? JSONDecoder().decode(Failure.self, from: data))?.error
                    ?? "The server returned status \(code)."
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
