import ApplicationServices
import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

struct Reply {
    let status: HTTPResponseStatus
    let type: String
    let data: Data

    /// `reason` lets the iPhone app explain a problem without reading the sentence.
    init(_ status: HTTPResponseStatus, _ message: String, reason: String? = nil) {
        self.status = status
        type = "application/json"
        data = try! JSONEncoder().encode(["message": message, "reason": reason].compactMapValues { $0 })
    }
    init(asset: Data, type: String) {
        status = .ok
        self.type = type
        data = asset
    }

    static let assets: [String: String] = [
        "/": "text/html; charset=utf-8", "/app.js": "text/javascript",
        "/style.css": "text/css", "/app.webmanifest": "application/manifest+json",
        "/icon.png": "image/png", "/touch.png": "image/png", "/small.png": "image/png",
        "/player.js": "text/javascript", "/control.js": "text/javascript", "/mic.js": "text/javascript", "/pcm.js": "text/javascript", "/sw.js": "text/javascript"
    ]

    static func asset(_ path: String) -> Reply? {
        guard let mime = assets[path] else { return nil }
        let root = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let file = root.resourceURL?.appendingPathComponent("Web/" + (path == "/" ? "index.html" : String(path.dropFirst()))),
              let data = try? Data(contentsOf: file) else { return Reply(.notFound, "Rebuild the Mac companion.") }
        return Reply(asset: data, type: mime)
    }

    init(jpeg: Data) {
        status = .ok
        type = "image/jpeg"
        data = jpeg
    }
}

struct Command: Decodable { let instruction: String; var id: UUID? }
struct PairRequest: Decodable { let code: String; let name: String }
struct AppPairRequest: Decodable { let code: String; let name: String; let key: Data; let signature: Data }
struct AppSessionRequest: Decodable { let device: UUID; let nonce: String; let signature: Data }

@MainActor
final class Router {
    let demo: Bool
    let gate: Gate
    var enabled = true
    var sharing = false {
        didSet { if !sharing { hiddenWindow = nil } }
    }
    var hiddenWindow: PreviewWindow?
    var controlling = false {
        didSet { lastInput = Date() }
    }
    /// Touch control switches itself off after this long without phone input.
    static let controlIdle: TimeInterval = 30 * 60
    private(set) var lastInput = Date()
    private(set) var lastFrame = Date.distantPast
    var viewing: Bool { Date().timeIntervalSince(lastFrame) < 4 }
    func expireControl() {
        if controlling, !demo, Date().timeIntervalSince(lastInput) > Self.controlIdle { controlling = false }
    }
    var inputBusy = false
    var sending = false
    var capturing = false
    var generation = 0
    var demoRunning = false
    /// Captures that never came back. A few are survivable, more means macOS needs a restart of Remote.
    private var hung = 0
    private var demoCount = 0
    /// The same request sent again gets the first answer instead of running twice.
    private var recent: [(id: UUID, device: UUID, text: String, at: ContinuousClock.Instant, work: Task<Reply, Never>)] = []
    static let repeatWindow: Duration = .seconds(120)
    let sky = Skydive()
    let voice: Voice

    init(demo: Bool, gate: Gate) {
        self.gate = gate
        self.demo = demo
        voice = Voice(demo: demo)
        sharing = demo
        controlling = demo
    }

    func route(_ method: HTTPMethod, _ path: String, _ body: Data, device: UUID) async -> Reply {
        guard gate.isPaired(device) else { return Reply(.unauthorized, "Pair this phone again.", reason: "unpaired") }
        // Leaving must work even while Remote is paused or the Mac is locked.
        if method == .POST, path == "/unpair" {
            unpair(device)
            return Reply(.ok, "Unpaired.")
        }
        if method == .POST, path == "/app/end" {
            gate.end(device)
            // Work this session started must not carry on after it ends.
            generation += 1
            return Reply(.ok, "Locked.")
        }
        // Stopping must work in the same cases.
        if method == .POST, path == "/stop" {
            voice.reset()
            generation += 1
            if demo { demoRunning = false; return Reply(.ok, "Demo stopped.") }
            return sky.stop()
        }
        guard enabled else { return Reply(.serviceUnavailable, "Remote paused on Mac.", reason: "paused") }
        if !demo && !Skydive.unlocked { return Reply(.locked, "Mac session unavailable.", reason: "locked") }
        let current = generation
        switch (method, path) {
        case (.GET, "/status"):
            if demo { return Reply(.ok, demoRunning ? "Demo command received. \(demoCount)" : "Demo ready.") }
            return Reply(.ok, sky.status)
        case (.GET, "/frame"):
            guard sharing else { return Reply(.forbidden, "On your Mac, choose Remote → Share Main Display in the top menu bar.", reason: "sharing") }
            guard !capturing else { return Reply(.tooManyRequests, "Preview busy.") }
            capturing = true
            defer { capturing = false }
            if demo { return Reply(jpeg: Preview.sample) }
            guard CGPreflightScreenCaptureAccess() else {
                return Reply(.serviceUnavailable, "Check Screen Recording permission and Mac display.", reason: "recording")
            }
            let selected = hiddenWindow
            guard hung < 3 else {
                return Reply(.serviceUnavailable, "Your Mac stopped sending pictures. Quit and reopen Remote on your Mac.", reason: "capture")
            }
            let picture = await limited(.seconds(8), late: { self.hung -= 1 }) { try? await Preview.frame(hiding: selected) }
            if case .late = picture {
                hung += 1
                return Reply(.serviceUnavailable, "Your Mac’s screen capture isn’t answering.", reason: "capture")
            }
            guard case .done(let made) = picture, let jpeg = made, enabled, sharing,
                  current == generation, gate.isPaired(device), Skydive.unlocked else {
                return Reply(.serviceUnavailable, "Check Screen Recording permission and Mac display.")
            }
            guard selected == hiddenWindow else { return Reply(.tooManyRequests, "Preview changed.") }
            lastFrame = Date()
            return Reply(jpeg: jpeg)
        case (.POST, "/input"):
            expireControl()
            guard controlling else {
                return Reply(.forbidden, "On your Mac, choose Remote → Allow Touch Control in the top menu bar.", reason: "control")
            }
            guard let input = try? JSONDecoder().decode(DirectInput.self, from: body), input.valid else {
                return Reply(.badRequest, "Unsupported input.")
            }
            guard !sending, !inputBusy else { return Reply(.tooManyRequests, "Still sending the last input.") }
            if demo { return Reply(.ok, "Demo input received.") }
            guard AXIsProcessTrusted() else {
                return Reply(.conflict, "Allow Accessibility for Skydive Remote on your Mac.", reason: "accessibility")
            }
            inputBusy = true
            lastInput = Date()
            defer { inputBusy = false }
            let done = await input.perform {
                self.enabled && self.controlling && self.generation == current &&
                    self.gate.isPaired(device) && Skydive.unlocked
            }
            return done ? Reply(.ok, "Done.") : Reply(.conflict, "Input interrupted. Check your Mac.")
        case (.POST, "/voice-ticket"), (.POST, "/voice-standby"):
            return voice.issue(standby: path == "/voice-standby")
        case (.POST, "/command"):
            guard let command = try? JSONDecoder().decode(Command.self, from: body),
                  !command.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  command.instruction.utf16.count <= 1000,
                  Line.plain(command.instruction)
            else { return Reply(.badRequest, "Use one line of up to 1,000 characters.") }
            let now = ContinuousClock.now
            recent.removeAll { now - $0.at > Self.repeatWindow }
            if let id = command.id, let first = recent.first(where: { $0.id == id && $0.device == device }) {
                guard first.text == command.instruction else { return Reply(.badRequest, "Send that again.") }
                return await first.work.value
            }
            guard !voice.busy else { return Reply(.conflict, "Finish speaking before sending text.") }
            guard !sending, !inputBusy else { return Reply(.conflict, "Another command is being entered.") }
            sending = true
            let work = Task { () -> Reply in
                defer { sending = false }
                if demo { demoRunning = true; demoCount += 1; return Reply(.ok, "Demo command received.") }
                return await sky.submit(command.instruction) {
                    self.enabled && self.generation == current && self.gate.isPaired(device)
                }
            }
            if let id = command.id { recent.append((id, device, command.instruction, now, work)) }
            return await work.value
        default: return Reply(.notFound, "Unknown request.")
        }
    }

    /// Ends the phone's open voice link and any gesture still in progress.
    func unpair(_ device: UUID) {
        if device == Gate.demoID { return }
        gate.remove(device)
        generation += 1
        voice.reset()
    }
}

enum Limited<T: Sendable>: Sendable { case done(T), late }

/// Waits for work that may never return. ScreenCaptureKit cannot be cancelled,
/// so the work is left behind, and `late` runs if it finishes after all.
@MainActor
func limited<T: Sendable>(_ time: Duration, late: @escaping @MainActor () -> Void, _ work: @escaping @Sendable () async -> T) async -> Limited<T> {
    var waiting: CheckedContinuation<Limited<T>, Never>?
    return await withCheckedContinuation { continuation in
        waiting = continuation
        Task { @MainActor in
            let value = await work()
            if let open = waiting { waiting = nil; open.resume(returning: .done(value)) } else { late() }
        }
        Task { @MainActor in
            try? await Task.sleep(for: time)
            if let open = waiting { waiting = nil; open.resume(returning: .late) }
        }
    }
}

// One small request per connection. No arbitrary key, file or shell operations.
private final class HTTPHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    let gate: Gate
    let router: Router
    var device: UUID?
    var head: HTTPRequestHead?
    var body = Data()
    var done = false
    var timeout: Scheduled<Void>?
    init(gate: Gate, router: Router) { self.gate = gate; self.router = router }

    func channelActive(context: ChannelHandlerContext) {
        let channel = context.channel
        limit(.seconds(12), channel)
        context.fireChannelActive()
    }
    private func limit(_ time: TimeAmount, _ channel: Channel) {
        timeout?.cancel()
        timeout = channel.eventLoop.scheduleTask(in: time) { [weak channel] in channel?.close(promise: nil) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !done else { return }
        let channel = context.channel
        switch unwrapInboundIn(data) {
        case .head(let request):
            if let problem = gate.refusal(headers: request.headers.map { ($0.name, $0.value) }) {
                done = true
                return send(Reply(.forbidden, problem), channel)
            }
            if request.method == .GET, request.uri == "/app/challenge" {
                done = true
                return send(Reply(.ok, gate.challenge()), channel)
            }
            if request.method == .POST, ["/app/pair", "/app/session"].contains(request.uri) {
                head = request
                return
            }
            if !gate.allowsWeb, request.uri == "/pair" || Reply.assets[request.uri] != nil {
                done = true
                return send(Reply(.forbidden, "The web page is turned off. Use the iPhone app."), channel)
            }
            if request.method == .GET, let asset = Reply.asset(request.uri) {
                done = true
                return send(asset, channel)
            }
            if request.method == .POST, request.uri == "/pair" {
                head = request
                return
            }
            device = gate.device(authorization: request.headers["authorization"])
            guard device != nil else {
                done = true
                return send(Reply(.unauthorized, "Pair this phone again.", reason: "session"), channel)
            }
            head = request
        case .body(let bytes):
            guard body.count + bytes.readableBytes <= 8192 else {
                done = true
                return send(Reply(.payloadTooLarge, "Request too large."), channel)
            }
            body.append(contentsOf: bytes.readableBytesView)
        case .end:
            guard let head else { return }
            done = true
            guard let device else {
                return send(head.uri == "/app/pair" ? appPair() : (head.uri == "/app/session" ? appSession() : pair()), channel)
            }
            // The whole request has arrived. Give the work its own time, so a slow
            // answer is not mistaken for a lost connection.
            limit(head.uri == "/command" ? .seconds(35) : .seconds(12), channel)
            Task { @MainActor [body, router] in
                guard channel.isActive else { return }
                let reply = await router.route(head.method, head.uri, body, device: device)
                channel.eventLoop.execute { self.send(reply, channel) }
            }
        }
    }

    private func pair() -> Reply {
        guard let wanted = try? JSONDecoder().decode(PairRequest.self, from: body),
              wanted.code.utf16.count <= 40, wanted.name.utf16.count <= 200 else {
            return Reply(.badRequest, "Enter the code shown on your Mac.")
        }
        switch gate.pair(code: wanted.code, name: wanted.name) {
        case .token(let token): return Reply(.ok, token)
        case .refused(let problem): return Reply(.unauthorized, problem)
        }
    }

    private func appPair() -> Reply {
        guard let wanted = try? JSONDecoder().decode(AppPairRequest.self, from: body), wanted.code.utf16.count <= 40,
              wanted.name.utf16.count <= 200, wanted.key.count == 65, wanted.signature.count == 64 else {
            return Reply(.badRequest, "Scan the code shown on your Mac.")
        }
        switch gate.register(code: wanted.code, name: wanted.name, key: wanted.key, signature: wanted.signature) {
        case .token(let id): return Reply(.ok, id)
        case .refused(let problem): return Reply(.unauthorized, problem, reason: "refused")
        }
    }

    private func appSession() -> Reply {
        guard let wanted = try? JSONDecoder().decode(AppSessionRequest.self, from: body),
              wanted.nonce.utf16.count == 64, wanted.signature.count == 64 else {
            return Reply(.badRequest, "Update Skydive Remote on your iPhone.")
        }
        switch gate.open(phone: wanted.device, nonce: wanted.nonce, signature: wanted.signature) {
        case .token(let token): return Reply(.ok, token)
        case .refused(let problem):
            return Reply(.unauthorized, problem, reason: problem == Gate.unknownPhone ? "unpaired" : "refused")
        }
    }

    private func send(_ reply: Reply, _ channel: Channel) {
        var headers = HTTPHeaders()
        if head?.uri == "/status", reply.status == .ok {
            headers.add(name: "X-Remote-Preview-Title", value: PreviewWindow.liveTitle)
        }
        headers.add(name: "Content-Type", value: reply.type)
        headers.add(name: "Content-Length", value: String(reply.data.count))
        headers.add(name: "Cache-Control", value: "no-store")
        headers.add(name: "X-Content-Type-Options", value: "nosniff")
        headers.add(name: "Referrer-Policy", value: "no-referrer")
        headers.add(name: "Content-Security-Policy", value: "default-src 'self'; img-src 'self' blob:; media-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'")
        headers.add(name: "Connection", value: "close")
        let response = HTTPResponseHead(version: .http1_1, status: reply.status, headers: headers)
        channel.write(HTTPServerResponsePart.head(response), promise: nil)
        let buffer = channel.allocator.buffer(bytes: reply.data)
        channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
        channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in channel.close(promise: nil) }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

/// Limits how many connections can be open, so idle ones cannot pile up.
private final class Slots: @unchecked Sendable {
    private let lock = NSLock()
    private var open = 0
    func take() -> Bool {
        lock.withLock {
            guard open < 48 else { return false }
            open += 1
            return true
        }
    }
    func free() { lock.withLock { open -= 1 } }
}

func listen(gate: Gate, router: Router, port: Int) throws -> Channel {
    let slots = Slots()
    return try ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            guard slots.take() else { return channel.close() }
            channel.closeFuture.whenComplete { _ in slots.free() }
            let http = HTTPHandler(gate: gate, router: router)
            return channel.pipeline.configureHTTPServerPipeline(withServerUpgrade: (
                upgraders: [voiceUpgrader(gate: gate, router: router)],
                completionHandler: { context in
                    http.timeout?.cancel()
                    context.pipeline.removeHandler(http, promise: nil)
                }
            )).flatMap {
                channel.pipeline.addHandler(http)
            }
        }.bind(host: "127.0.0.1", port: port).wait()
}
