#if os(iOS)
import AVFoundation
#endif
import SwiftUI

/// Reads the QR code of `pi-remote pair`, or the same link as text. Pairing
/// starts only here, never from a link that opened the app.
struct PiRemotePairingScreen: View {
    let library: PiRemoteLibrary
    @State private var pasted = ""
    @State private var problem: String?
    #if os(iOS)
    @State private var camera = PiRemoteScanner.Access.unknown
    @State private var enterLink = false
    #endif
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(title: "コンピュータを追加") {
                HomeButton(title: "閉じる", symbol: "xmark") { dismiss() }
            } trailing: {
                if case .done = library.pairing?.step {
                    HomeButton(title: "完了", symbol: "checkmark") { dismiss() }
                }
            }
            if let pairing = library.pairing { progress(pairing.step, joins: pairing.joins) } else { reading }
        }
        .piRemotePrivate()
        .interactiveDismissDisabled(library.pairing != nil)
    }

    /// Computers that another device of this account already uses need no code.
    @ViewBuilder private var joinable: some View {
        let hosts = library.joinable
        if !hosts.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("ほかの端末でつなぎ済み").font(.headline)
                Text("つなぎ済みのスマホや Mac で許可すると、QR コードなしで使えます。")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(hosts) { host in
                    Button { library.join(host, label: ThisDevice.name) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "laptopcomputer")
                            Text(PiRemoteText.line(host.label)).lineLimit(2)
                            Spacer()
                            Text("許可を求める").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 58)
                        .background(HomeStyle.panel, in: .rect(cornerRadius: 16))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 8)
        }
    }

    private var command: some View {
        Button {
            CopyTextButton.copy("pi-remote pair")
            copied = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "terminal")
                Text("pi-remote pair").font(.subheadline.monospaced()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
            }
            // A command that wraps inside a word can't be read.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, 16).frame(minHeight: 58)
            .background(HomeStyle.panel, in: .rect(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "コピーしました" : "pi-remote pair をコピー")
    }

    #if os(macOS)
    /// The link is on the clipboard of this Mac, or comes over from the other computer.
    private var reading: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("この Mac").font(.headline)
                here
                Divider()
                joinable
                Text("ほかのコンピュータ").font(.headline)
                step(1, "つなぐコンピュータのターミナルで、次のコマンドを実行します。") { command }
                step(2, "QR コードの下に表示される、tachyon-ai:// で始まるリンクをコピーして、ここに貼り付けます。") {
                    HStack {
                        TextField("tachyon-ai:// で始まるリンク", text: $pasted).literalInput()
                            .textFieldStyle(.roundedBorder).onSubmit { use(pasted) }
                        PasteButton(payloadType: String.self) { texts in
                            Task { @MainActor in use(texts.first ?? "") }
                        }
                    }
                }
                step(3, "ここに出る 6 桁の数字がターミナルと同じなら、ターミナルで許可します。") { EmptyView() }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                HStack {
                    Spacer()
                    Button("登録する") { use(pasted) }
                        .buttonStyle(.borderedProminent)
                        .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("自分のコンピュータのターミナルに表示されたリンクだけを使ってください。リンクは5分で使えなくなります。リンクが表示されないときは、pi-remote を 0.9.7 以降に更新してください。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .homeColumn().padding(.vertical, 20)
        }
        // pi-remote may start while this is open.
        .task {
            while !Task.isCancelled {
                await library.joinHere()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder private var here: some View {
        switch library.here {
        case .joined:
            Label("つながっています。会話は一覧に出ます。", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .joining:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("つないでいます…").foregroundStyle(.secondary)
            }
        case .left:
            Button("この Mac をつなぐ") { joinAgain() }.buttonStyle(.borderedProminent)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("もう一度つなぐ") { joinAgain() }
        case .absent:
            Text("pi-remote 0.9.7 以降が動いていると、自動でつながります。見つからないときは、ターミナルで pi-remote pair を実行してください。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func joinAgain() { Task { await library.joinHere(again: true) } }

    private func step(_ number: Int, _ text: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.callout.bold()).monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
    }
    #else
    private var reading: some View {
        ScrollView {
            VStack(spacing: 20) {
                joinable.padding(.top, 24)
                Text("コンピュータのQRコードを読み取る").font(.title2.bold()).multilineTextAlignment(.center).padding(.top, 42)
                Text("自分のMacやLinuxサーバーに表示したコードを使ってください。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                scanArea.padding(.top, 12)
                VStack(alignment: .leading, spacing: 14) {
                    Text("コンピュータでの準備").font(.headline)
                    Text("ターミナルを開いて、次のコマンドを実行するとペアリング用のQRコードが表示されます。")
                        .font(.subheadline).foregroundStyle(.secondary).lineSpacing(5)
                    command
                }.padding(.top, 22)
                if !enterLink, let problem { Text(problem).foregroundStyle(.red).font(.footnote) }
            }
            .homeColumn().padding(.bottom, 12)
        }
        .safeAreaInset(edge: .bottom) {
            HomeAction(title: "コピーしたリンクで登録", symbol: "link", color: HomeStyle.fill,
                       foreground: HomeStyle.ink) { enterLink = true }
                .homeColumn().padding(.vertical, 12)
                .background(HomeStyle.paper)
        }
        .sheet(isPresented: $enterLink, onDismiss: { pasted = "" }) {
            NavigationStack {
                Form {
                    Section {
                        PasteButton(payloadType: String.self) { texts in
                            Task { @MainActor in use(texts.first ?? "") }
                        }
                        TextField("tachyon-ai:// で始まるリンク", text: $pasted)
                            .literalInput().keyboardType(.URL)
                            .onSubmit { use(pasted) }
                        Button("このリンクで登録") { use(pasted) }
                            .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } footer: {
                        Text("自分のコンピュータのターミナルに表示されたリンクだけを使ってください。")
                    }
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                .navigationTitle("リンクで登録").inlineTitle()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { enterLink = false } } }
            }
            .presentationDetents([.medium, .large])
            .piRemotePrivate()
        }
        .task { camera = await PiRemoteScanner.access() }
    }

    private var scanArea: some View {
        Color(red: 0.13, green: 0.14, blue: 0.16)
            .aspectRatio(1.1, contentMode: .fit)
            .overlay {
                switch camera {
                case .allowed:
                    if !enterLink {
                        PiRemoteScanner(read: use).accessibilityLabel("QR コードを読み取るカメラ")
                    }
                case .unknown: ProgressView().tint(.white)
                case .missing, .denied:
                    VStack(spacing: 16) {
                        Image(systemName: "laptopcomputer").font(.system(size: 48))
                        if camera == .denied {
                            Button("カメラの設定を開く") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }.foregroundStyle(.white)
                        } else {
                            Text("カメラが使えない場合は\nリンクで登録できます。")
                                .font(.footnote).multilineTextAlignment(.center)
                        }
                    }.foregroundStyle(.white.opacity(0.8))
                }
            }
            .overlay {
                GeometryReader { frame in
                    Path { path in
                        let w = frame.size.width, h = frame.size.height
                        for (x, dx): (CGFloat, CGFloat) in [(0, 1), (w, -1)] {
                            for (y, dy): (CGFloat, CGFloat) in [(0, 1), (h, -1)] {
                                path.move(to: CGPoint(x: x + dx * 32, y: y))
                                path.addLine(to: CGPoint(x: x + dx * 12, y: y))
                                path.addQuadCurve(to: CGPoint(x: x, y: y + dy * 12), control: CGPoint(x: x, y: y))
                                path.addLine(to: CGPoint(x: x, y: y + dy * 32))
                            }
                        }
                    }.stroke(.white, style: .init(lineWidth: 3, lineCap: .round))
                }.padding(.horizontal, 54).padding(.vertical, 48).allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 28))
            .frame(maxWidth: 346)
    }

    #endif

    private func use(_ text: String) {
        guard library.unlocked, library.presented, library.pairing == nil else { return }
        do {
            let link = try PiRemoteLink(text)
            problem = nil
            #if os(iOS)
            enterLink = false
            #endif
            pasted = ""
            library.pair(link, label: ThisDevice.name)
        } catch PiRemoteLink.Failure.version {
            problem = "新しい形式のコードです。このアプリを更新してください。"
        } catch {
            problem = "pi-remote pair の QR コードやリンクではありません。"
        }
    }

    private func progress(_ step: PiRemotePairing.Step, joins: Bool) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                switch step {
                case .connecting:
                    ProgressView().controlSize(.large)
                    Text("コンピュータに接続しています…").font(.headline)
                case .confirm(let digits):
                    Text(joins ? "つなぎ済みの端末で許可してください" : "コンピュータにも同じ数字が出ていますか？").font(.title3.weight(.semibold))
                    Text(digits.prefix(3) + " " + digits.suffix(3))
                        .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(.quaternary, in: .rect(cornerRadius: 16))
                        .accessibilityLabel(digits.map(String.init).joined(separator: " "))
                    Text(joins ? "つなぎ済みのスマホや Mac で Tachyon AI の Workspace を開くと、確認が出ます。同じ数字なら許可してください。違うときは断ってください。"
                         : "同じなら、コンピュータで許可してください。違うときは、コンピュータで断ってこの画面をキャンセルしてください。")
                        .foregroundStyle(.secondary)
                    ProgressView(joins ? "許可を待っています…" : "コンピュータでの許可を待っています…").font(.callout).padding(.top, 8)
                case .done(let mac):
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("「\(mac.label)」を追加しました").font(.title3.weight(.semibold))
                    Text("一覧から選ぶと、コンピュータの pi を操作できます。").foregroundStyle(.secondary)
                case .failed(let reason):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text("追加できませんでした").font(.title3.weight(.semibold))
                    Text(reason).foregroundStyle(.secondary)
                    Button(joins ? "戻る" : ThisDevice.readAgain) { library.cancelPairing() }.buttonStyle(.borderedProminent)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}

#if os(iOS)
private struct PiRemoteScanner: UIViewControllerRepresentable {
    enum Access { case unknown, allowed, denied, missing }

    let read: (String) -> Void

    static func access() async -> Access {
        guard AVCaptureDevice.default(for: .video) != nil else { return .missing }
        return await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
    }

    func makeUIViewController(context: Context) -> PiRemoteCamera { PiRemoteCamera(read: read) }
    func updateUIViewController(_ camera: PiRemoteCamera, context: Context) { camera.read = read }
}

private final class PiRemoteCamera: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var read: (String) -> Void
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "pi-remote-camera")
    private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?
    /// The camera reports a code many times a second.
    private var last: String?

    init(read: @escaping (String) -> Void) {
        self.read = read
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        let output = AVCaptureMetadataOutput()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = output.availableMetadataObjectTypes.filter { $0 == .qr }
        let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
        observation = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async {
                guard let connection = self?.preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
        self.rotation = rotation
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        queue.async { [session] in session.startRunning() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        queue.async { [session] in session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
        last = text
        read(text)
    }
}
#endif
