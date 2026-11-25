import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import Network

@main
struct MorphHostApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var folder: URL?
    @State private var games: [ScannedGame] = []
    @State private var address: String?
    @State private var message = "Choose the folder that holds your game files."
    @State private var picking = false
    @State private var scanning = false
    private let server = LibraryServer()

    /// One stable catalog token per install, so the address the TV already knows keeps
    /// working when the app is reopened. A missing or malformed saved value is replaced.
    private static func catalogToken() -> String {
        let key = "catalogToken"
        if let saved = UserDefaults.standard.string(forKey: key), QRPair.isToken(saved) {
            return saved
        }
        let fresh = LibraryServer.makeToken()
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    /// Simulator builds always share on loopback so CI can screenshot and probe the real UI;
    /// devices keep using the Wi-Fi address.
    private func currentHost() -> String? {
        #if targetEnvironment(simulator)
        return "127.0.0.1"
        #else
        return NetworkInfo.wifiIPv4()
        #endif
    }

    /// Simulator-only demo state so CI screenshots and checks exercise the real sharing UI:
    /// seeds a one-file library, starts sharing on loopback and arms a fixed test pair token.
    /// None of this runs on a device.
    #if targetEnvironment(simulator)
    private static let simulatorPairToken = "0123456789abcdef0123456789abcdef"
    private static let selfCheckLock = NSLock()

    private static func seedSimulatorLibrary() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sim-demo-library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("CI Demo Game.chd")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: Data(repeating: 0x20, count: 4096))
        }
        return dir
    }

    /// Simulator-only: appends one timestamped line to Documents/selfcheck.txt so CI can read
    /// endpoint checks and listener state from the app container without any networking.
    static func selfCheckLog(_ line: String) {
        selfCheckLock.lock()
        defer { selfCheckLock.unlock() }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent("selfcheck.txt")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (existing + stamp + " " + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Simulator-only: minimal HTTP GET over NWConnection (no ATS involvement) so the app
    /// can verify its own server from inside the sandbox. Returns (status code, body).
    private static func codeText(_ c: Int) -> String { c == -2 ? "timeout" : String(c) }

    private static func selfCheckGet(_ path: String) async -> (Int, Data) {
        await withCheckedContinuation { continuation in
            let conn = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 8787)!, using: .tcp)
            var resumed = false
            var accumulated = Data()
            func finish(_ code: Int, _ data: Data) {
                if !resumed { resumed = true; conn.cancel(); continuation.resume(returning: (code, data)) }
            }
            func receiveMore() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 8 * 1024 * 1024) { data, _, isComplete, _ in
                    if let data { accumulated.append(data) }
                    if isComplete || data == nil {
                        if let range = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                            let header = String(data: accumulated[..<range.lowerBound], encoding: .utf8) ?? ""
                            let code = Int(header.split(separator: " ").dropFirst().first ?? "-1") ?? -1
                            finish(code, Data(accumulated[range.upperBound...]))
                        } else {
                            finish(-1, Data())
                        }
                    } else {
                        receiveMore()
                    }
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: Data("GET \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8),
                              completion: .contentProcessed { _ in receiveMore() })
                case .failed, .cancelled:
                    finish(-1, Data())
                default:
                    break
                }
            }
            let q = DispatchQueue(label: "selfcheck.http")
            conn.start(queue: q)
            q.asyncAfter(deadline: .now() + 10) { finish(-2, Data()) }
        }
    }

    /// Simulator-only: verifies the app's own endpoints from inside the sandbox (pair route,
    /// catalog, and the game file itself, which also proves file access) and logs one line each.
    private func simulatorSelfCheck(catalogAddress: String) async {
        try? await Task.sleep(nanoseconds: 2_000_000_000) // let the resume-restart settle first
        Self.selfCheckLog("SELFCHECK token " + Self.catalogToken())
        let (pc, pb) = await Self.selfCheckGet("/morph-library/q_" + Self.simulatorPairToken)
        let pairOK = pc == 200 && (String(data: pb, encoding: .utf8)?.contains("\"format\":\"morph-games-library-pair\"") ?? false)
        Self.selfCheckLog("SELFCHECK pair \(Self.codeText(pc)) \(pairOK ? "ok" : "bad")")
        let catPath = catalogAddress.components(separatedBy: ":8787").last ?? "/"
        let (cc, cb) = await Self.selfCheckGet(catPath)
        let catOK = cc == 200 && (String(data: cb, encoding: .utf8)?.contains("CI Demo Game") ?? false)
        Self.selfCheckLog("SELFCHECK catalog \(Self.codeText(cc)) \(catOK ? "ok" : "bad")")
        let (fc, fb) = await Self.selfCheckGet(catPath.replacingOccurrences(of: "catalog.json", with: "g/0"))
        let fileOK = fc == 200 && fb.count == 4096
        Self.selfCheckLog("SELFCHECK file \(Self.codeText(fc)) bytes=\(fb.count) \(fileOK ? "ok" : "bad")")
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Library host").font(.title2).bold()
            Text(message).font(.callout).foregroundStyle(.secondary)
            Button("Choose game folder") { picking = true }
            if !games.isEmpty { Text("\(games.count) games found") }
            Button(address == nil ? "Start sharing" : "Refresh sharing") { startSharing() }
                .disabled(games.isEmpty)
            if let address {
                Text("Type this address on the TV (Connect phone):").font(.footnote)
                Text(address).font(.footnote.monospaced()).textSelection(.enabled)
                Button("Scan TV QR instead") { scanning = true }
                Text("Keep this app open with the screen on while a game loads.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding()
        .onAppear {
            #if targetEnvironment(simulator)
            server.onLog = { Self.selfCheckLog("SERVER " + $0) }
            if folder == nil, let dir = Self.seedSimulatorLibrary() {
                folder = dir
                games = LibraryScanner.scan(root: dir)
                if !games.isEmpty {
                    startSharing()
                    server.armPairing(token: Self.simulatorPairToken)
                    if let addr = address {
                        Task { await simulatorSelfCheck(catalogAddress: addr) }
                    }
                }
            }
            #endif
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { choose(url) }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                QRScannerSheet { code in
                    scanning = false
                    handleScanned(code)
                }
                .navigationTitle("Scan the TV code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { scanning = false }
                    }
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, address != nil { resumeSharing() }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func choose(_ url: URL) {
        server.stop()                      // never serve files after their folder access is released
        address = nil
        folder?.stopAccessingSecurityScopedResource()
        guard url.startAccessingSecurityScopedResource() else { message = "Could not open that folder."; return }
        folder = url
        games = LibraryScanner.scan(root: url)
        message = games.isEmpty ? "No supported games found in that folder." : "Ready."
    }

    private func startSharing() {
        guard let host = currentHost() else {
            message = "No home Wi-Fi address found. Connect to Wi-Fi first."; return
        }
        do {
            try server.start(games: games, baseHost: host, token: Self.catalogToken())
            address = server.catalogURL(host: host)
            UIApplication.shared.isIdleTimerDisabled = true
            message = "Sharing."
        } catch { message = "Could not start sharing: \(error.localizedDescription)" }
    }

    /// iOS suspends the listener while the app is in the background; coming back to the
    /// foreground restarts it with the same token, so the TV's stored address works again
    /// as long as the phone kept the same Wi-Fi address.
    private func resumeSharing() {
        guard !games.isEmpty else { return }
        guard let host = currentHost() else {
            address = nil
            message = "Back, but no home Wi-Fi address was found. Reconnect to Wi-Fi, then start sharing again."
            return
        }
        do {
            try server.start(games: games, baseHost: host, token: Self.catalogToken())
            let resumed = server.catalogURL(host: host)
            if resumed == address {
                message = "Sharing again with the same address."
            } else {
                message = "Sharing again, but the Wi-Fi address changed. Use the new address below, or scan the TV QR."
            }
            address = resumed
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            address = nil
            message = "Back, but sharing could not restart: \(error.localizedDescription)"
        }
    }

    private func handleScanned(_ code: String) {
        do {
            let qr = try QRPair.parse(code)
            server.armPairing(token: qr.token)
            message = "TV code read. Keep this screen open - the TV will connect within a few seconds."
        } catch let error as LibraryQRError {
            message = error.description
        } catch {
            message = "Could not use that QR code."
        }
    }
}

/// Camera sheet that scans the QR the TV shows. Falls back to a text message when the
/// camera is unavailable (simulator) or access is denied; typing the address always works.
struct QRScannerSheet: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {}
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var fallbackLabel: UILabel?
    private var fired = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            setupCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.setupCamera() }
                    else { self.showFallback("Camera access was not allowed. Type the address on the TV instead.") }
                }
            }
        default:
            showFallback("Camera access is off in Settings. Type the address on the TV instead.")
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        fallbackLabel?.frame = view.bounds.insetBy(dx: 24, dy: 24)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning() }
        }
    }

    private func setupCamera() {
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            showFallback("Camera is not available here. Type the address on the TV instead.")
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            showFallback("Camera is not available here. Type the address on the TV instead.")
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.frame = view.bounds
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    private func showFallback(_ text: String) {
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        label.frame = view.bounds.insetBy(dx: 24, dy: 24)
        view.addSubview(label)
        fallbackLabel = label
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !fired,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue else { return }
        fired = true
        onCode?(value)
    }
}
