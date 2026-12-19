import SwiftUI
import UIKit

/// What another Harbor shows over everything on this iPhone: its code, the title being opened and short notices.
/// It has a window of its own that lets touches through, but for the button that stops the search for a source.
@Observable
@MainActor
final class HarborReceiverOverlay {
    static let shared = HarborReceiverOverlay()

    struct Pairing: Equatable { var code: String; var device: String }
    struct Opening: Equatable { var title: String; var poster: URL? }

    var pairing: Pairing? { didSet { refresh() } }
    var opening: Opening? { didSet { refresh() } }
    private(set) var notice: String?
    /// Where the button is; only touches there are kept from what is below.
    @ObservationIgnored fileprivate var button = CGRect.zero

    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    private init() {}

    func show(notice text: String) {
        notice = text
        refresh()
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.notice = nil
            self.refresh()
        }
    }

    private func refresh() {
        hideTask?.cancel()
        if pairing != nil || opening != nil || notice != nil {
            guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let created = OverlayWindow(windowScene: scene)
            // Below the app lock, which stays on top of everything.
            created.windowLevel = .alert
            created.backgroundColor = .clear
            created.overrideUserInterfaceStyle = .dark
            let host = UIHostingController(rootView: HarborReceiverOverlayView())
            host.view.backgroundColor = .clear
            created.rootViewController = host
            created.isHidden = false
            window = created
        } else if window != nil {
            // Let the fade finish before the window goes.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.window?.isHidden = true
                self.window = nil
            }
        }
    }

    private final class OverlayWindow: UIWindow {
        override var canBecomeKey: Bool { false }
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            HarborReceiverOverlay.shared.opening != nil && HarborReceiverOverlay.shared.button.contains(point)
        }
    }
}

private struct HarborReceiverOverlayView: View {
    @State private var model = HarborReceiverOverlay.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let pairing = model.pairing { code(pairing).transition(.scale(scale: 0.95).combined(with: .opacity)) }
            VStack(spacing: 10) {
                if let opening = model.opening { finding(opening).transition(.move(edge: .top).combined(with: .opacity)) }
                if let notice = model.notice {
                    Text(notice).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(maxWidth: 420, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: model.pairing)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: model.opening)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: model.notice)
        .tint(Color.accent)
    }

    private func code(_ pairing: HarborReceiverOverlay.Pairing) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right").font(.title).foregroundStyle(Color.accent)
            Text("Pair \(pairing.device)").font(.title3.weight(.semibold)).fontDesign(.serif).foregroundStyle(Color.ink).lineLimit(1)
            Text("Enter this code there").font(.subheadline).foregroundStyle(Color.inkMuted)
            Text(pairing.code).font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit().tracking(10)
                .foregroundStyle(Color.ink).padding(.leading, 10)
                .accessibilityLabel(pairing.code.map(String.init).joined(separator: " "))
            Text("Not you? Ignore this and it goes away in two minutes.").font(.footnote).foregroundStyle(Color.inkMuted)
                .multilineTextAlignment(.center)
        }
        .padding(26)
        .frame(maxWidth: 330)
        .background(Color.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
    }

    private func finding(_ opening: HarborReceiverOverlay.Opening) -> some View {
        HStack(spacing: 12) {
            if let poster = opening.poster {
                AsyncImage(url: poster) { $0.resizable().scaledToFill() } placeholder: { Color.white.opacity(0.08) }
                    .frame(width: 34, height: 50).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(opening.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1)
                Text("Finding a source…").font(.footnote).foregroundStyle(Color.inkMuted)
            }
            Spacer(minLength: 8)
            ProgressView().tint(Color.ink)
            Button { HarborReceiver.shared.cancelOpening() } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold)).foregroundStyle(Color.inkMuted).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Stop")
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.button = $0 }
        }
        .padding(.leading, 14).padding(.vertical, 8)
        .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// For the remote's settings page.
struct HarborReceiverSection: View {
    @State private var receiver = HarborReceiver.shared
    @State private var isOn = HarborReceiver.shared.isEnabled

    var body: some View {
        Section {
            Toggle("Let other Pier apps play here", isOn: $isOn)
                .onChange(of: isOn) { receiver.isEnabled = isOn }
            ForEach(receiver.devices) { device in
                Label(device.name, systemImage: "dot.radiowaves.left.and.right")
                    .swipeActions { Button("Forget", role: .destructive) { receiver.forget(device.id) } }
                    .contextMenu { Button("Forget", systemImage: "trash", role: .destructive) { receiver.forget(device.id) } }
            }
        } footer: {
            Text("A TV or computer with Pier can move what it plays to this \(CastHere.name) while Pier is open here. It asks for a code the first time.")
        }
        .harborRows()
    }
}
