import AVFoundation
import SwiftUI

/// Reads the QR code of `pi remote pair`, or the same link as text. Pairing
/// starts only here, never from a link that opened the app.
struct PiRemotePairingScreen: View {
    let library: PiRemoteLibrary
    @State private var pasted = ""
    @State private var problem: String?
    @State private var camera = PiRemoteScanner.Access.unknown
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                if let pairing = library.pairing { progress(pairing.step) } else { reading }
            }
            .navigationTitle("Mac を追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .done = library.pairing?.step {
                    ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                }
            }
        }
        .piRemotePrivate()
        .interactiveDismissDisabled(library.pairing != nil)
    }

    private var reading: some View {
        Form {
            Section {
                switch camera {
                case .allowed:
                    PiRemoteScanner(read: use)
                        .frame(height: 280)
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("QR コードを読み取るカメラ")
                case .denied:
                    Text("カメラを使えません。設定で許可するか、下の欄にリンクを貼り付けてください。")
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                case .missing: Text("このデバイスではカメラを使えません。下の欄にリンクを貼り付けてください。")
                case .unknown: ProgressView().frame(maxWidth: .infinity)
                }
            } footer: {
                Text("Mac のターミナルで pi remote pair を実行すると、QR コードが表示されます。自分の Mac に表示したものだけを読み取ってください。")
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            Section("読み取れないとき") {
                HStack {
                    Text("コピーしたリンクで登録")
                    Spacer(minLength: 8)
                    PasteButton(payloadType: String.self) { texts in
                        Task { @MainActor in use(texts.first ?? "") }
                    }
                    .labelStyle(.titleAndIcon)
                }
                TextField("tachyon-ai:// で始まるリンク", text: $pasted)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onSubmit { use(pasted) }
                Button("このリンクで登録") { use(pasted) }
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task { camera = await PiRemoteScanner.access() }
    }

    private func use(_ text: String) {
        do {
            let link = try PiRemoteLink(text)
            problem = nil
            pasted = ""
            library.pair(link, label: UIDevice.current.name)
        } catch PiRemoteLink.Failure.version {
            problem = "新しい形式の QR コードです。このアプリを更新してください。"
        } catch {
            problem = "pi remote pair の QR コードやリンクではありません。"
        }
    }

    private func progress(_ step: PiRemotePairing.Step) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                switch step {
                case .connecting:
                    ProgressView().controlSize(.large)
                    Text("Mac に接続しています…").font(.headline)
                case .confirm(let digits):
                    Text("Mac にも同じ数字が出ていますか？").font(.title3.weight(.semibold))
                    Text(digits.prefix(3) + " " + digits.suffix(3))
                        .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(.quaternary, in: .rect(cornerRadius: 16))
                        .accessibilityLabel(digits.map(String.init).joined(separator: " "))
                    Text("同じなら、Mac で許可してください。違うときは、Mac で断ってこの画面をキャンセルしてください。")
                        .foregroundStyle(.secondary)
                    ProgressView("Mac での許可を待っています…").font(.callout).padding(.top, 8)
                case .done(let mac):
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("「\(mac.label)」を追加しました").font(.title3.weight(.semibold))
                    Text("一覧から選ぶと、Mac の pi を操作できます。").foregroundStyle(.secondary)
                case .failed(let reason):
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    Text("追加できませんでした").font(.title3.weight(.semibold))
                    Text(reason).foregroundStyle(.secondary)
                    Button("もう一度読み取る") { library.cancelPairing() }.buttonStyle(.borderedProminent)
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
