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
        model.openApp = { [weak self] url in self?.openContainingApp(url) ?? false }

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

    /// Share extensions have no public way to open their app; this walks the responder chain to UIApplication.
    private func openContainingApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.isKind(of: NSClassFromString("UIApplication") ?? NSObject.self), current.responds(to: selector),
               let imp = current.method(for: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(imp, to: OpenURL.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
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
    var openApp: ((URL) -> Bool)?

    var isPaired: Bool { SharedConfig.baseURL != nil }

    func load(from items: [NSExtensionItem]) async {
        link = await Self.extractLink(from: items)
        phase = link == nil ? .failed("В том, чем вы поделились, нет ссылки.") : .ready
    }

    /// The app does the downloading (extensions are too limited for it): queue the link and open Glasswave.
    func send() {
        guard let link else { return }
        SharedConfig.defaults.set(format, forKey: SharedConfig.Key.format)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // the link travels inside the URL, so this works even without a shared App Group
        var c = URLComponents(string: "glasswave://add")!
        c.queryItems = [URLQueryItem(name: "url", value: link), URLQueryItem(name: "format", value: format)]
        if let url = c.url, openApp?(url) == true {
            phase = .sent
            Task {
                try? await Task.sleep(for: .seconds(0.4))
                close?()
            }
        } else {
            SharedConfig.enqueue(link, format: format)
            phase = .queued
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

    private var isPairedForFormats: Bool {
        model.isPaired && SharedConfig.defaults.string(forKey: "downloadOn") == "computer"
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .reading:
            ProgressView().frame(maxWidth: .infinity)
        case .ready, .sending:
            if isPairedForFormats {
                Picker("Формат на компьютере", selection: $model.format) {
                    Text("AAC").tag("m4a")
                    Text("MP3").tag("mp3")
                    Text("FLAC").tag("flac")
                }
                .pickerStyle(.segmented)
            }
            Button(action: model.send) {
                Text("Скачать")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color(white: 0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        case .sent:
            Label("Открываю Glasswave…", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(red: 0.62, green: 0.82, blue: 0.72))
        case .queued:
            Label("Ссылка сохранена. Откройте Glasswave — песня начнёт скачиваться сразу.",
                  systemImage: "tray.and.arrow.down.fill")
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
