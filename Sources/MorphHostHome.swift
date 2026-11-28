import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import Network
import UIKit

@main
struct MorphHostApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

/// Follows the phone's language: Arabic when the phone is set to Arabic, English otherwise.
/// Every visible string goes through this helper.
func isArabic() -> Bool {
    (Locale.preferredLanguages.first ?? "en").hasPrefix("ar")
}

func t(_ en: String, _ ar: String) -> String {
    isArabic() ? ar : en
}

/// "1 game" / "3 games" in English, "3 لعبة" in Arabic.
func gamesLabel(_ n: Int) -> String {
    if isArabic() { return "\(n) لعبة" }
    return n == 1 ? "1 game" : "\(n) games"
}

func gamesReadyLabel(_ n: Int) -> String {
    if isArabic() { return "\(n) لعبة جاهزة" }
    return n == 1 ? "1 game ready" : "\(n) games ready"
}

/// Soft rounded card used for every block on the screen. Uses semantic system colors so it
/// follows light and dark mode without hardcoded whites or blacks.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var folder: URL?
    @State private var games: [ScannedGame] = []
    @State private var address: String?
    @State private var message = t("Choose the folder that holds your game files.",
                                  "اختار المجلد اللي فيه ملفات الألعاب.")
    @State private var picking = false
    @State private var scanning = false
    @State private var copied = false
    private let server = LibraryServer()

    private var sharing: Bool { address != nil }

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
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    statusCard
                    libraryCard
                    if let address { addressCard(address) }
                    tipsCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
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
                .navigationTitle(t("Scan the TV code", "امسح رمز التلفزيون"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(t("Cancel", "إلغاء")) { scanning = false }
                    }
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, address != nil { resumeSharing() }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// "http://192.168.1.4:8787" and "/<token>/catalog.json" shown on separate lines so the
    /// long address stays readable on a phone screen.
    private func addressParts(_ value: String) -> (host: String, path: String) {
        guard let range = value.range(of: ":8787") else { return (value, "") }
        return (String(value[..<range.upperBound]), String(value[range.upperBound...]))
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.55)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 54, height: 54)
                .overlay(
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                )
            VStack(alignment: .leading, spacing: 3) {
                Text("MorphHost")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(t("Your game library, on the TV", "مكتبة ألعابك على التلفزيون"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(sharing ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 10, height: 10)
                Text(sharing ? t("Sharing", "جارٍ المشاركة") : t("Not sharing", "المشاركة متوقفة"))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                if !games.isEmpty {
                    Text(gamesLabel(games.count))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    private var libraryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Game folder", "مجلد الألعاب"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder?.lastPathComponent ?? t("No folder chosen", "مفيش مجلد مختار"))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(games.isEmpty
                         ? t("Pick the folder that holds your .chd games", "اختار المجلد اللي فيه ملفات chd")
                         : gamesReadyLabel(games.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if folder != nil {
                    Button(t("Change", "تغيير")) { picking = true }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                }
            }
            if folder == nil {
                Button {
                    picking = true
                } label: {
                    Label(t("Choose game folder", "اختيار مجلد الألعاب"), systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
            }
        }
        .card()
    }

    private func addressCard(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("TV address", "عنوان المكتبة للتلفزيون"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            VStack(alignment: .leading, spacing: 4) {
                Text(addressParts(value).host)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                Text(addressParts(value).path)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            )
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = value
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: {
                    Label(copied ? t("Copied", "تم النسخ") : t("Copy", "نسخ"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    scanning = true
                } label: {
                    Label(t("Scan TV QR", "مسح QR"), systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            Text(t("Type this on the TV under Connect phone, or scan the QR it shows.",
                   "اكتب العنوان ده في التلفزيون في Connect phone، أو امسح رمز QR اللي بيظهر."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    private var tipsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Text(t("Keep this app open with the screen on while a game loads.",
                       "سيب التطبيق مفتوح والشاشة شغالة لحد ما اللعبة تحمّل."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "wifi")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(t("The phone and the TV must be on the same Wi-Fi.",
                       "الموبايل والتلفزيون لازم يكونوا على نفس الواي فاي."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
    }

    private var actionBar: some View {
        VStack(spacing: 0) {
            Button {
                sharing ? stopSharing() : startSharing()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: sharing ? "stop.fill" : "play.fill")
                    Text(sharing ? t("Stop sharing", "إيقاف المشاركة") : t("Start sharing", "بدء المشاركة"))
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(sharing ? Color(uiColor: .secondarySystemGroupedBackground) : Color.accentColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(sharing ? Color.red.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .foregroundStyle(sharing ? Color.red : Color.white)
            }
            .disabled(games.isEmpty)
            .opacity(games.isEmpty ? 0.5 : 1)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Sharing

    private func choose(_ url: URL) {
        server.stop()                      // never serve files after their folder access is released
        address = nil
        UIApplication.shared.isIdleTimerDisabled = false
        folder?.stopAccessingSecurityScopedResource()
        guard url.startAccessingSecurityScopedResource() else {
            message = t("Could not open that folder.", "مش قادر أفتح المجلد ده.")
            return
        }
        folder = url
        games = LibraryScanner.scan(root: url)
        message = games.isEmpty
            ? t("No supported games found in that folder.", "مفيش ألعاب مدعومة في المجلد ده.")
            : t("Ready. Start sharing when you want the TV to connect.", "جاهز. ابدأ المشاركة لما تحب التلفزيون يتوصل.")
    }

    private func startSharing() {
        guard let host = currentHost() else {
            message = t("No home Wi-Fi address found. Connect to Wi-Fi first.",
                        "مش لاقي عنوان واي فاي. وصّل التلفزيون والموبايل على الواي فاي الأول.")
            return
        }
        do {
            try server.start(games: games, baseHost: host, token: Self.catalogToken())
            address = server.catalogURL(host: host)
            UIApplication.shared.isIdleTimerDisabled = true
            message = t("Sharing. Open Morph Games on the TV and connect.",
                        "بيشارك. افتح Morph Games على التلفزيون واتوصل.")
        } catch {
            message = t("Could not start sharing: ", "مش قادر أبدأ المشاركة: ") + error.localizedDescription
        }
    }

    private func stopSharing() {
        server.stop()
        address = nil
        UIApplication.shared.isIdleTimerDisabled = false
        message = t("Sharing stopped. The TV cannot connect until you start again.",
                    "المشاركة اتوقفت. التلفزيون مش هيتوصل لحد ما تبدأ تاني.")
    }

    /// iOS suspends the listener while the app is in the background; coming back to the
    /// foreground restarts it with the same token, so the TV's stored address works again
    /// as long as the phone kept the same Wi-Fi address.
    private func resumeSharing() {
        guard !games.isEmpty else { return }
        guard let host = currentHost() else {
            address = nil
            message = t("Back, but no home Wi-Fi address was found. Reconnect to Wi-Fi, then start sharing again.",
                        "رجعت، بس مفيش عنوان واي فاي. وصّل الواي فاي وابدأ المشاركة تاني.")
            return
        }
        do {
            try server.start(games: games, baseHost: host, token: Self.catalogToken())
            let resumed = server.catalogURL(host: host)
            if resumed == address {
                message = t("Sharing again with the same address.",
                            "بيشارك تاني بنفس العنوان.")
            } else {
                message = t("Sharing again, but the Wi-Fi address changed. Use the new address below, or scan the TV QR.",
                            "بيشارك تاني، بس عنوان الواي فاي اتغير. استخدم العنوان الجديد تحت أو امسح رمز QR.")
            }
            address = resumed
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            address = nil
            message = t("Back, but sharing could not restart: ", "رجعت، بس المشاركة مشتغلتش: ") + error.localizedDescription
        }
    }

    private func handleScanned(_ code: String) {
        do {
            let qr = try QRPair.parse(code)
            server.armPairing(token: qr.token)
            message = t("TV code read. Keep this screen open - the TV will connect within a few seconds.",
                        "قريت رمز التلفزيون. سيب الشاشة دي مفتوحة، التلفزيون هيتوصل في ثواني.")
        } catch let error as LibraryQRError {
            message = error.description
        } catch {
            message = t("Could not use that QR code.", "مش قادر أستخدم رمز QR ده.")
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
                    else { self.showFallback(t("Camera access was not allowed. Type the address on the TV instead.",
                                               "الكاميرا مش مسموح لها. اكتب العنوان على التلفزيون بدالها.")) }
                }
            }
        default:
            showFallback(t("Camera access is off in Settings. Type the address on the TV instead.",
                           "الكاميرا مقفولة من الإعدادات. اكتب العنوان على التلفزيون بدالها."))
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
            showFallback(t("Camera is not available here. Type the address on the TV instead.",
                           "الكاميرا مش متاحة هنا. اكتب العنوان على التلفزيون بدالها."))
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            showFallback(t("Camera is not available here. Type the address on the TV instead.",
                           "الكاميرا مش متاحة هنا. اكتب العنوان على التلفزيون بدالها."))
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
