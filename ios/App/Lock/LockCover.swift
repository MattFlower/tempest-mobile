import Observation
import SwiftUI
import TempestKit
import UIKit

/// Draws the lock over everything the app has on screen: a window of its
/// own, above sheets and alerts, which a view in the app's window could not
/// cover.
///
/// It also tells the lock when the app comes and goes, from UIKit's own
/// notifications: the picture for the app switcher is taken as soon as the
/// app is out of front, so the cover has to be up before they return.
@MainActor
final class LockCover {
    private let lock: AppLock
    private var window: UIWindow?
    private weak var appWindow: UIWindow?
    private var observers: [any NSObjectProtocol] = []

    init(lock: AppLock) { self.lock = lock }

    /// Called once the app's window is in its scene, before its first frame.
    func attach(to appWindow: UIWindow) {
        guard let scene = appWindow.windowScene, window == nil else { return }
        self.appWindow = appWindow
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: LockView(lock: lock))
        window.accessibilityViewIsModal = true
        self.window = window

        func on(_ name: Notification.Name, _ act: @escaping @MainActor (AppLock) -> Void) {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: scene, queue: nil) {
                    [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        act(self.lock)
                        self.draw()
                    }
                })
        }
        on(UIScene.willDeactivateNotification) { $0.becameInactive() }
        on(UIScene.didEnterBackgroundNotification) { $0.enteredBackground() }
        on(UIScene.didActivateNotification) { $0.becameActive() }
        if scene.activationState == .foregroundActive { lock.becameActive() }
        follow()
    }

    /// Draw now, and again whenever the lock changes by itself.
    private func follow() {
        withObservationTracking {
            _ = (lock.isCovered, lock.isLocked)
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        draw()
    }

    private func draw() {
        guard let window else { return }
        if lock.isCovered {
            window.isHidden = false
            // Locked, it takes the keyboard too: keys typed on a hardware
            // keyboard must not reach the terminal underneath.
            if lock.isLocked, !window.isKeyWindow { window.makeKey() }
        } else if !window.isHidden {
            window.isHidden = true
            // Its first responder, and so the keyboard, come back with it.
            appWindow?.makeKey()
        }
    }
}

/// Finds the window it is put in, for the cover.
struct LockCoverAnchor: UIViewRepresentable {
    let cover: LockCover

    func makeUIView(context: Context) -> Finder { Finder(cover: cover) }
    func updateUIView(_ view: Finder, context: Context) {}

    final class Finder: UIView {
        private let cover: LockCover

        init(cover: LockCover) {
            self.cover = cover
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { cover.attach(to: window) }
        }
    }
}

/// What the cover shows: that this is Tempest, and how to open it. Nothing
/// about any Mac or agent.
private struct LockView: View {
    let lock: AppLock
    @ScaledMetric(relativeTo: .largeTitle) private var symbol: CGFloat = 44

    var body: some View {
        ZStack {
            Palette.ground.ignoresSafeArea()
            // Only out of front: the app switcher's picture says no more.
            if lock.isLocked {
                GeometryReader { room in
                    ScrollView {
                        words
                            .padding(32)
                            .frame(maxWidth: .infinity, minHeight: room.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: symbol))
                    .foregroundStyle(Palette.subtext)
                    .accessibilityLabel("Tempest is covered")
            }
        }
        .tint(Palette.blue)
    }

    private var words: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill")
                .font(.system(size: symbol))
                .foregroundStyle(Palette.subtext)
                .accessibilityHidden(true)
            Text("Tempest is locked")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            if case .locked(let why?) = lock.state {
                Text(why).font(.callout).foregroundStyle(Palette.subtext)
            }
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("Unlock", systemImage: LockAsking.symbol)
                    .foregroundStyle(Palette.onBlue)
                    .frame(minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .disabled(lock.state == .asking)
            .keyboardShortcut(.defaultAction)
        }
        .multilineTextAlignment(.center)
    }
}
