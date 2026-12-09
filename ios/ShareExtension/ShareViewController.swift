import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Share → Glasswave": sends the shared link to the computer (or queues it if the computer is away).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        model.close = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }

        let host = UIHostingController(rootView: ShareView(model: model))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.load(from: items) }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable {
        case reading, ready, sending, sent, queued, failed(String)
    }

    @Published var phase: Phase = .reading
    @Published var link: String?
    @Published var format: String = SharedConfig.format
    var close: (() -> Void)?

    var isPaired: Bool { SharedConfig.baseURL != nil }

    func load(from items: [NSExtensionItem]) async {
        link = await Self.extractLink(from: items)
        phase = link == nil ? .failed("В том, чем вы поделились, нет ссылки.") : .ready
    }

    func send() {
        guard let link else { return }
        SharedConfig.defaults.set(format, forKey: SharedConfig.Key.format)
        phase = .sending
        Task {
            do {
                try await SharedConfig.send(url: link, format: format)
                phase = .sent
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                try? await Task.sleep(for: .seconds(1.3))
                close?()
            } catch SharedConfig.SendError.rejected(let message) {
                phase = .failed(message)
            } catch SharedConfig.SendError.notPaired {
                phase = .failed(SharedConfig.SendError.notPaired.localizedDescription)
            } catch {
                // computer away (phone not at home): keep the link, the app sends it later
                SharedConfig.enqueue(link, format: format)
                phase = .queued
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    private static func extractLink(from items: [NSExtensionItem]) async -> String? {
        let providers = items.flatMap { $0.attachments ?? [] }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let item = try? await p.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil),
               let url = (item as? URL) ?? (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }),
               let link = SharedConfig.firstLink(in: url.absoluteString) {
                return link
            }
        }
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let item = try? await p.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil),
               let text = (item as? String) ?? (item as? Data).flatMap({ String(data: $0, encoding: .utf8) }),
               let link = SharedConfig.firstLink(in: text) {
                return link
            }
        }
        // Some apps put the link in the item's text
        for item in items {
            if let text = item.attributedContentText?.string, let link = SharedConfig.firstLink(in: text) {
                return link
            }
        }
        return nil
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Скачать в Glasswave").font(.headline)
                    Spacer()
                    Button { model.close?() } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.1), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Закрыть")
                }

                if let link = model.link {
                    HStack(spacing: 10) {
                        Image(systemName: "link").foregroundStyle(.secondary)
                        Text(link).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                    }
                }

                content
            }
            .padding(20)
            .frame(maxWidth: 520)
            .modifier(SheetGlass())
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .preferredColorScheme(.dark)
        .tint(Color(white: 0.96))
        .animation(.snappy, value: model.phase)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .reading:
            ProgressView().frame(maxWidth: .infinity)
        case .ready, .sending:
            if !model.isPaired {
                Text("Сначала откройте Glasswave и подключите компьютер по QR-коду.")
                    .font(.subheadline)
                    .foregroundStyle(Color(red: 0.95, green: 0.74, blue: 0.48))
                if !SharedConfig.isGroupAvailable {
                    Text("Если компьютер уже подключён, переустановите приложение через SideStore или AltStore: им нужен доступ к общей папке приложения (App Group).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("Формат", selection: $model.format) {
                    Text("AAC").tag("m4a")
                    Text("MP3").tag("mp3")
                    Text("FLAC").tag("flac")
                }
                .pickerStyle(.segmented)

                Button(action: model.send) {
                    HStack {
                        if model.phase == .sending { ProgressView().tint(.black) }
                        Text(model.phase == .sending ? "Отправляю…" : "Скачать")
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color(white: 0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(model.phase == .sending)
            }
        case .sent:
            Label("Отправлено на компьютер. Песня сохранится в iPhone, когда откроете Glasswave.",
                  systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.62, green: 0.82, blue: 0.72))
        case .queued:
            Label("Компьютер сейчас недоступен. Ссылка сохранена и отправится сама, когда он будет на связи и вы откроете Glasswave.",
                  systemImage: "tray.and.arrow.up.fill")
                .font(.subheadline)
            Button("Готово") { model.close?() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.95, green: 0.74, blue: 0.48))
            Button("Закрыть") { model.close?() }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
    }
}

private struct SheetGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        } else {
            content
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.7))
        }
    }
}
