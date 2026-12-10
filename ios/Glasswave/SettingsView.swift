import AVFoundation
import SwiftUI

struct SettingsView: View {
    @Environment(Server.self) private var server
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @AppStorage(SharedConfig.Key.format, store: SharedConfig.defaults) private var format = "m4a"
    @AppStorage("autoSave") private var autoSave = true
    @AppStorage("downloadOn", store: SharedConfig.defaults) private var downloadOn = PhoneDownloader.Destination.phone.rawValue
    @AppStorage(NewYear.key) private var newYear = NewYear.inSeason
    @State private var scanning = false
    @State private var confirmWipe = false
    @State private var confirmDisconnect = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Кто скачивает", selection: $downloadOn) {
                        Text("Сам iPhone").tag(PhoneDownloader.Destination.phone.rawValue)
                        Text("Компьютер").tag(PhoneDownloader.Destination.computer.rawValue)
                    }
                } header: {
                    Text("Скачивание")
                } footer: {
                    Text(downloadOn == "computer" && server.isConfigured
                         ? "Компьютер умеет больше сайтов и конвертирует в MP3 или FLAC. Песни с YouTube, SoundCloud и Spotify iPhone скачает сам, если компьютер не в сети."
                         : "iPhone сам скачивает песни с YouTube, YouTube Music, SoundCloud и Spotify — компьютер не нужен. Ссылки с других сайтов уйдут на компьютер, если он подключён.")
                }

                Section {
                    if server.isConfigured {
                        LabeledContent("Компьютер") {
                            HStack(spacing: 6) {
                                Circle().fill(statusColor).frame(width: 7, height: 7)
                                Text(statusText)
                            }
                        }
                        LabeledContent("Адрес", value: server.displayAddress)
                        Button("Подключить другой компьютер") { scanning = true }
                        Button("Отключиться", role: .destructive) { confirmDisconnect = true }
                    } else {
                        Button { scanning = true } label: { Label("Сканировать QR-код", systemImage: "qrcode.viewfinder") }
                        PairPasteButton()
                    }
                } header: {
                    Text("Компьютер с Glasswave (необязательно)")
                } footer: {
                    if case .offline(let reason) = server.status { Text(reason) }
                }

                Section {
                    Picker("Формат на компьютере", selection: $format) {
                        ForEach(AudioFormat.all) { Text($0.label).tag($0.id) }
                    }
                    Toggle("Сохранять на iPhone автоматически", isOn: $autoSave)
                        .tint(Palette.success)
                } header: {
                    Text("Загрузка")
                } footer: {
                    Text("Готовые песни сразу копируются в iPhone и играют без интернета. AAC — лучший выбор для iPhone: файлы меньше, звук такой же.\n\nСсылки можно отправлять из YouTube, Safari и других приложений: «Поделиться» → Glasswave.")
                }

                Section {
                    Toggle("Новогодние игрушки", isOn: $newYear)
                        .tint(Palette.success)
                } header: {
                    Text("Оформление")
                } footer: {
                    Text("Игрушки качаются, когда наклоняешь или встряхиваешь iPhone, и вздрагивают от нажатий. Если включено «Уменьшение движения», они висят неподвижно.")
                }

                Section {
                    LabeledContent("Офлайн-треки", value: Plural.tracks(library.tracks.count))
                    LabeledContent("Занято", value: Format.bytes(library.totalBytes))
                    if !library.failed.isEmpty {
                        Button("Повторить неудачные сохранения") { library.retryFailed() }
                    }
                    Button("Удалить все песни с iPhone", role: .destructive) { confirmWipe = true }
                        .disabled(library.tracks.isEmpty)
                } header: {
                    Text("На этом iPhone")
                } footer: {
                    Text("Файлы также видны в приложении «Файлы» → На iPhone → Glasswave → Музыка.")
                }
            }
            .navigationTitle("Настройки")
            .screen()
            .sheet(isPresented: $scanning) { ScannerSheet() }
            .confirmationDialog("Удалить все песни с iPhone?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Удалить \(Plural.tracks(library.tracks.count))", role: .destructive) {
                    player.stop()
                    library.deleteAll()
                }
            } message: {
                Text("На компьютере они останутся, их можно будет сохранить снова.")
            }
            .confirmationDialog("Отключиться от компьютера?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Отключиться", role: .destructive) { server.disconnect() }
            } message: {
                Text("Песни на iPhone останутся и будут играть офлайн.")
            }
        }
    }

    private var statusText: String {
        switch server.status {
        case .online: return "На связи"
        case .connecting: return "Подключение…"
        case .offline: return "Не в сети"
        case .notConfigured: return "Не подключён"
        }
    }

    private var statusColor: Color {
        switch server.status {
        case .online: return Palette.success
        case .connecting: return .secondary
        default: return Palette.warning
        }
    }
}

/// Shown on the Download tab until the phone is paired.
struct ConnectCard: View {
    @State private var scanning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.8))
            Text("Подключите компьютер").font(.title3.weight(.semibold))
            Text("Песни скачивает Glasswave на компьютере, а iPhone сохраняет их себе. В Glasswave на компьютере нажмите кнопку с телефоном и отсканируйте QR-код.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { scanning = true } label: {
                    Label("Сканировать", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(GlassButtonStyle())
                PairPasteButton()
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .font(.body.weight(.semibold))
        }
        .padding(18)
        .glass(cornerRadius: 24)
        .padding(.top, 8)
        .sheet(isPresented: $scanning) { ScannerSheet() }
    }
}

/// Paste the pairing link copied on the computer (no paste-permission prompt).
struct PairPasteButton: View {
    @Environment(Server.self) private var server
    @State private var failed = false

    var body: some View {
        PasteButton(payloadType: String.self) { strings in
            let text = strings.first ?? ""
            Task { @MainActor in failed = !server.configure(pairLink: text) }
        }
        .buttonBorderShape(.capsule)
        .tint(.white.opacity(0.16))
        .alert("Это не ссылка Glasswave", isPresented: $failed) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("Скопируйте на компьютере ссылку вида http://192.168…:8765/?t=… и попробуйте снова.")
        }
    }
}

struct ScannerSheet: View {
    @Environment(Server.self) private var server
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var denied = AVCaptureDevice.authorizationStatus(for: .video) == .denied

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if denied {
                EmptyState(symbol: "camera",
                           title: "Нет доступа к камере",
                           message: "Разрешите камеру: Настройки → Glasswave → Камера. Или скопируйте ссылку на компьютере и вставьте её.")
            } else {
                QRScannerView { code in
                    if server.configure(pairLink: code) {
                        dismiss()
                    } else {
                        error = "Этот QR-код не от Glasswave."
                    }
                }
                .ignoresSafeArea()

                RoundedRectangle(cornerRadius: 34, style: .continuous)
                    .strokeBorder(.white.opacity(0.85), lineWidth: 3)
                    .frame(width: 250, height: 250)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                            .glass(cornerRadius: 22, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Закрыть")
                }
                Spacer()
                Text(error ?? "Наведите камеру на QR-код в окне Glasswave на компьютере")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glass(cornerRadius: 20)
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.onCode = onCode
    }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var lastCode: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = self.session
        DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let code = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              code != lastCode else { return }
        lastCode = code
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCode?(code)
    }
}
