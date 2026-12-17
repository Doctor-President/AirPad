import UIKit
import SwiftUI

// MARK: - Launch hand-off (2026-12-16)

/// Launch hand-off (T, 2026-12-16: "a half second of the app being blank before populating … a splash screen animation
/// with the AirPad logo may obviate this"; ruled "yes" with three conditions). The AirPad mark covers the moment between
/// the app's first frame and the library's entries landing, then hands off at once:
/// 1. **It never outlasts the load.** On screen only while the library is opening (`CorpusStore.libraryOpening`); no
///    minimum, no fixed length. The entries land → a 0.15 s cross-fade (Reduce Motion: a cut).
/// 2. **Capture skips it.** A launch straight into Quick Capture (the Control, the Action button, `airpad://quikcapture`)
///    never shows it, and a capture that arrives after it went up removes it in the same frame (no fade).
/// 3. **Mechanism first, T's motion second.** The existing mark (`LaunchMark`: the `AirPadLogo` vector at 64 pt, the lock
///    screen's size, in the ink colour of each appearance) and a plain fade. T's own animation replaces `LaunchMarkView`'s
///    content later; it has to tolerate being cut at any frame, because the load decides its length.
///
/// iPhone and iPad only: the Mac (Catalyst) is unchanged in this run.
///
/// The mark lives in its own window above the app (like the lock cover), so it covers the Librarian panel too and never
/// touches the view tree underneath: the entries are read, committed and laid out exactly as without it.
enum LaunchHandoffMode: String, CaseIterable {
    /// The mark is in the system launch screen (Info.plist `UILaunchScreen`) and stays until the hand-off.
    case held
    /// The app's first frame is the plain ground; the mark fades in (0.2 s) and stays until the hand-off.
    case fadesIn = "fade"
    /// Today's behaviour: no mark in the app (the system launch screen still shows what Info.plist gives it).
    case off

    var label: String {
        switch self {
        case .held: return "Logo held"
        case .fadesIn: return "Logo fades in"
        case .off: return "Off"
        }
    }

    /// UserDefaults key and launch argument (`-LaunchHandoff held|fade|off`; the argument domain wins over the stored value).
    static let key = "LaunchHandoff"
    /// What builds without the testing switch use.
    static let shipped: LaunchHandoffMode = .held

    static var current: LaunchHandoffMode {
        #if DEBUG || DEVSWITCHES || PERFLOG
        if let raw = UserDefaults.standard.string(forKey: key), let m = LaunchHandoffMode(rawValue: raw) { return m }
        #endif
        return shipped
    }
}

@MainActor
final class LaunchHandoff {
    static let shared = LaunchHandoff()

    private enum Phase { case idle, showing, awaitingCapture, handingOff, done }
    private var phase: Phase = .idle
    private var window: LaunchHandoffWindow?
    private var shownAt: CFTimeInterval = 0

    /// The cross-fade when the entries land (under 0.2 s by the directive).
    static let handOffSeconds: TimeInterval = 0.15
    /// "Logo fades in": how long the mark takes to come up.
    static let fadeInSeconds: TimeInterval = 0.2
    /// Never stuck behind the mark: if the library has not opened by then, the places' own "Opening your library…" takes
    /// over (it is what they show anyway).
    static let failsafeSeconds: TimeInterval = 20

    /// Called once from `SceneDelegate.scene(_:willConnectTo:)`, after any capture link or Control hand-off was read, so
    /// the mark is in the app's first frame.
    func install(in scene: UIWindowScene) {
        #if targetEnvironment(macCatalyst)
        phase = .done
        #else
        guard phase == .idle else { return }
        let mode = LaunchHandoffMode.current
        guard mode != .off else { phase = .done; LaunchClock.mark("handoff.skipped", "off"); return }
        if AppRouter.pendingQuikCapture || AppRouter.shared?.entryMode == .quikCapture {
            phase = .done; LaunchClock.mark("handoff.skipped", "capture"); return
        }
        #if DEBUG
        // The headless fixtures that replace the app's content never open the library (AirPadApp's DEBUG branches).
        let d = UserDefaults.standard
        if d.bool(forKey: "SPRCaretMeasure") || ["PARITYShot", "Screen", "CalloutGallery", "SPINEGATE"].contains(where: { !(d.string(forKey: $0) ?? "").isEmpty }) {
            phase = .done; return
        }
        #endif
        let w = LaunchHandoffWindow(windowScene: scene)
        w.windowLevel = .normal + 1   // above the app and its panel; under the lock window (.alert + 1)
        w.backgroundColor = .clear
        w.rootViewController = LaunchMarkController(fadesIn: mode == .fadesIn)
        w.isHidden = false
        window = w
        phase = .showing
        shownAt = CACurrentMediaTime()
        LaunchClock.mark("handoff.shown", mode.rawValue)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.failsafeSeconds) { [weak self] in
            guard let self, self.phase == .showing else { return }
            self.handOff(animated: false, reason: "failsafe")
        }
        #endif
    }

    /// The library's entries are in the store (`CorpusStore.libraryOpening` went false): hand off now.
    func libraryOpened() {
        if phase == .idle { phase = .done; return }   // the library opened before a window existed: never show it
        guard phase == .showing else { return }
        handOff(animated: true, reason: "entries")
    }

    /// Quick Capture was asked for while the mark is up (`AppRouter.entryMode` became `.quikCapture`). The mark goes in
    /// this frame; the plain ground (the capture screen's own ground) stays until the capture screen has drawn, so the
    /// place underneath (Recents, not yet replaced) never shows for a frame. Nothing waits on it: the window takes no
    /// touches from here.
    func captureOpened() {
        switch phase {
        case .idle:
            phase = .done
        case .showing:
            phase = .awaitingCapture
            window?.isUserInteractionEnabled = false
            (window?.rootViewController as? LaunchMarkController)?.showGroundOnly()
            LaunchClock.mark("handoff.start", String(format: "capture · mark on screen %.0f ms", (CACurrentMediaTime() - shownAt) * 1000))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in   // the capture screen never came
                if self?.phase == .awaitingCapture { self?.finish() }
            }
        case .handingOff:
            window?.layer.removeAllAnimations()   // mid-fade: gone now, not faded over the capture screen
            finish()
        case .awaitingCapture, .done:
            break
        }
    }

    /// The capture screen is in the view tree (`QuikCaptureView.onAppear`): the ground goes right after its frame commits.
    func captureShown() {
        guard phase == .awaitingCapture else { return }
        DispatchQueue.main.async { [weak self] in
            if self?.phase == .awaitingCapture { self?.finish() }
        }
    }

    /// True while the mark covers the app (tests and the launch clock).
    var isShowing: Bool { phase == .showing }

    private func handOff(animated: Bool, reason: String) {
        guard let w = window else { phase = .done; return }
        phase = .handingOff
        w.isUserInteractionEnabled = false   // touches reach the app from the first frame of the hand-off
        LaunchClock.mark("handoff.start", String(format: "%@ · mark on screen %.0f ms", reason, (CACurrentMediaTime() - shownAt) * 1000))
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: Self.handOffSeconds, delay: 0, options: [.curveEaseOut, .beginFromCurrentState],
                           animations: { w.alpha = 0 }, completion: { [weak self] _ in
                               if self?.phase == .handingOff { self?.finish() }
                           })
        } else {
            finish()
        }
    }

    private func finish() {
        guard let w = window else { phase = .done; return }
        w.isHidden = true
        w.rootViewController = nil
        window = nil
        phase = .done
        LaunchClock.mark("handoff.done")
    }
}

/// The hand-off's window follows the SYSTEM appearance, as the system launch screen does, so nothing jumps between them;
/// the app's own Appearance choice (`AppearanceApplier` sets every window) applies underneath and the cross-fade carries
/// the difference.
final class LaunchHandoffWindow: UIWindow {
    override var overrideUserInterfaceStyle: UIUserInterfaceStyle {
        get { .unspecified }
        set { }
    }
}

/// The launch ground and the mark, laid out exactly as the system launch screen lays out `UILaunchScreen`'s
/// `UIColorName` + `UIImageName` (the image at its own size, centred on the whole screen), so the app's first frame
/// matches it pixel for pixel. Below the mark, a slow open still says "Opening your library…" (after 0.6 s, as the places do).
final class LaunchMarkController: UIViewController {
    private let fadesIn: Bool
    private let mark = UIImageView(image: UIImage(named: "LaunchMark"))

    init(fadesIn: Bool) { self.fadesIn = fadesIn; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = UIView()
        v.backgroundColor = UIColor(named: "LaunchGround")
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        mark.contentMode = .center
        mark.frame = view.bounds
        mark.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mark.isAccessibilityElement = true
        mark.accessibilityLabel = "AirPad"
        mark.accessibilityIdentifier = "launchHandoff.mark"
        if fadesIn { mark.alpha = 0 }
        view.addSubview(mark)
        // The note is built only when a slow open needs it (0.6 s, as the places do): building a SwiftUI host at launch
        // cost ~20 ms before the app's first frame (launch clock A/B), and a quick open never shows it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.addOpeningNote() }
    }

    private func addOpeningNote() {
        guard view.window != nil, !mark.isHidden else { return }
        let note = UIHostingController(rootView: LibraryOpeningNote(compact: true, delay: .zero).provideAppBodyFont())
        note.view.backgroundColor = .clear
        note.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(note)
        view.addSubview(note.view)
        let markHalf = (mark.image?.size.height ?? 64) / 2
        NSLayoutConstraint.activate([
            note.view.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            note.view.topAnchor.constraint(equalTo: view.centerYAnchor, constant: markHalf + 20),
        ])
        note.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard fadesIn, mark.alpha == 0 else { return }
        if UIAccessibility.isReduceMotionEnabled { mark.alpha = 1; return }
        UIView.animate(withDuration: LaunchHandoff.fadeInSeconds, delay: 0, options: [.curveEaseOut]) { self.mark.alpha = 1 }
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .default }

    /// Capture is opening: the mark and the note go in this frame; the ground stays until the capture screen has drawn.
    func showGroundOnly() {
        view.subviews.forEach { $0.isHidden = true }
    }
}

#if DEBUG || DEVSWITCHES
/// "Launch (testing)" (Settings › About, tap the version five times): which launch T sees, on one build. Takes effect at
/// the next launch. The system launch screen is fixed by the build (it holds the mark), so it can't follow this switch.
struct LaunchHandoffTestingPanel: View {
    @State private var mode = LaunchHandoffMode.current
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Launch (testing)").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppearancePalette.ink)
            Picker("Launch", selection: Binding(get: { mode }, set: { mode = $0; UserDefaults.standard.set($0.rawValue, forKey: LaunchHandoffMode.key) })) {
                ForEach(LaunchHandoffMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).font(.system(size: 12)).accessibilityIdentifier("launchHandoffTesting")
            Text("What covers the moment before your entries appear when AirPad opens. Applies the next time AirPad opens from closed (swipe it away first).")
                .font(.system(size: 11)).foregroundStyle(AppearancePalette.ink.opacity(0.55))
        }
        .padding(.top, 8)
    }
}
#endif
