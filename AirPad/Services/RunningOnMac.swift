import Foundation

/// Mac batch A — the one answer to "is this AirPad on a Mac?". `isMacCatalystApp` is true for the Catalyst build and
/// for the iPhone app run on an Apple silicon Mac (`isiOSAppOnMac` is false under Catalyst, so it can't be used).
enum RunningOnMac {
    static let isMac: Bool = ProcessInfo.processInfo.isMacCatalystApp
}

extension Notification.Name {
    /// Mac batch D7 — Tab into the Librarian column: its Ask field takes the keyboard.
    static let macFocusLibrarianAsk = Notification.Name("macFocusLibrarianAsk")
}

import SwiftUI

extension View {
    /// Mac batch C6 — Settings and Chats as sheets on the Mac: about 720 × 640, down to 560 × 480 in a small window.
    /// iPhone / iPad: unchanged.
    @ViewBuilder func macSheetSize() -> some View {
        #if targetEnvironment(macCatalyst)
        self.frame(minWidth: 560, idealWidth: 720, maxWidth: .infinity, minHeight: 480, idealHeight: 640, maxHeight: .infinity)
            .presentationSizing(.fitted)
        #else
        self
        #endif
    }
}

extension RunningOnMac {
    /// Mac D0.11 (T N8) — choose-one pickers open as popovers anchored to their button on the Mac and iPad.
    static var usesPickerPopovers: Bool { isMac || UIDevice.current.userInterfaceIdiom == .pad }
}

extension View {
    /// Mac D0.11 (T N8) — a choose-one picker anchored to this view: a popover on the Mac and iPad (a click outside
    /// closes it, like any popover), nothing here on iPhone (the caller keeps its sheet for iPhone, gated on
    /// `!RunningOnMac.usesPickerPopovers`). `onDismiss` runs when it closes, as a sheet's would.
    @ViewBuilder func pickerPopover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil,
                                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        if RunningOnMac.usesPickerPopovers {
            self.appPopover(isPresented: isPresented, arrowEdge: .bottom) {   // D fix-up B1 — carries the app objects
                content()
                    .frame(minWidth: 340, idealWidth: 380, maxWidth: 440, minHeight: 360, idealHeight: 520, maxHeight: 640)
                    .presentationCompactAdaptation(.popover)
            }
            .onChange(of: isPresented.wrappedValue) { _, shown in if !shown { onDismiss?() } }
        } else {
            self
        }
    }
}

extension View {
    /// E fix-up 6 (M3) — a button that draws its own shape (a round icon, a glass circle, a pill) gets no second box
    /// on the Mac. Under "Optimize for Mac" a default-style SwiftUI Button is a bordered push button: its bezel sat
    /// behind the shape (T: a square box behind the media viewer's round play button). iPhone / iPad: unchanged.
    @ViewBuilder func macPlainButton() -> some View {
        #if targetEnvironment(macCatalyst)
        buttonStyle(.plain)
        #else
        self
        #endif
    }

    /// Mac D0.11 (T N8) — a sheet that closed only by a swipe gets a visible × (top trailing) and Esc on the Mac, where
    /// a sheet has no swipe. iPhone / iPad: unchanged.
    @ViewBuilder func macSheetClose() -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(MacSheetCloseButton())
        #else
        self
        #endif
    }
}

private struct MacSheetCloseButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        // A row of its own above the content (an overlay sat on the Tip Jar's first line).
        content.safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Spacer()
                closeButton
            }
        }
    }

    private var closeButton: some View {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(AppearancePalette.ink.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .background(AppearancePalette.ink.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .padding(.top, 12)
            .padding(.trailing, 12)
            .accessibilityLabel("Close")
            .help("Close")
            .accessibilityIdentifier("sheetClose")
    }
}

extension View {
    /// Mac batch D4 — an entry's body as a centred reading column: a comfortable measure (720 pt at most) in the middle
    /// of whatever width the entry is given. iPhone / iPad: unchanged.
    @ViewBuilder func macReadingColumn() -> some View {
        #if targetEnvironment(macCatalyst)
        self.frame(maxWidth: 720).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }
}

extension View {
    /// Mac fix-up X7 — a sheet's detents. On the Mac a sheet is a fixed-size window sheet with no drag to resize, so
    /// detents only got between a trackpad scroll and the content (T: the Proposals sheet didn't scroll); there it's a
    /// plain sheet whose content scrolls. iPhone / iPad: the detents, unchanged.
    @ViewBuilder func sheetDetents(_ detents: Set<PresentationDetent>) -> some View {
        #if targetEnvironment(macCatalyst)
        self.presentationContentInteraction(.scrolls)
        #else
        self.presentationDetents(detents)
        #endif
    }
}

#if targetEnvironment(macCatalyst)
import UIKit

extension RunningOnMac {
    /// Mac batch C1 — AppKit's window list, through the runtime (Catalyst has no AppKit import).
    private static var appKitWindows: (key: NSObject?, all: [NSObject]) {
        guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = cls.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject
        else { return (nil, []) }
        let all = (app.value(forKey: "windows") as? [NSObject] ?? [])
            .filter { ($0.value(forKey: "visible") as? NSNumber)?.boolValue == true }
        return (app.value(forKey: "keyWindow") as? NSObject, all)
    }

    /// File › Close Window: the window's own close, the same as its close button. (For a one-window app UIKit's
    /// `requestSceneSessionDestruction` does nothing, and the system Close item is disabled.)
    @MainActor static func closeFrontWindow() {
        let w = appKitWindows
        guard let window = w.key ?? w.all.first(where: { ($0.value(forKey: "canBecomeMainWindow") as? NSNumber)?.boolValue == true })
        else { return }
        window.perform(NSSelectorFromString("performClose:"), with: nil)
    }

    /// The main window's frame in screen points (DEBUG checks).
    @MainActor static var mainWindowFrame: CGRect? {
        let w = appKitWindows
        guard let window = w.key ?? w.all.first else { return nil }
        return (window.value(forKey: "frame") as? NSValue)?.cgRectValue
    }

    /// Visible app windows (DEBUG checks).
    static var visibleWindowCount: Int { appKitWindows.all.count }
}
#endif

#if DEBUG
import UIKit

extension RunningOnMac {
    /// `-MacReport` — one log line per Mac-sensitive answer, for the Mac launch check (no input automation there).
    @MainActor static func report() {
        let lines = [
            "isMac=\(isMac) deviceNoun=\(ModelRouter.deviceNoun)",
            "cameraAvailable=\(CameraCaptureView.cameraAvailable) motionAvailable=\(FlutedGlass.shared.motionAvailable) tiltRunning=\(FlutedGlass.shared.tiltRunning)",
            "displaySize=\(Int(DisplaySize.screenWidth))x\(Int(DisplaySize.screenHeight)) screen=\(Int(DisplaySize.screen?.bounds.width ?? 0))x\(Int(DisplaySize.screen?.bounds.height ?? 0)) scale=\(DisplaySize.scale)",
            "lock: method=\(AppLock.shared.method) require=\"\(AppLock.shared.requireLabel)\" unlock=\"\(AppLock.shared.unlockLabel)\"",
            "localModel.isAvailable=\(LocalModelService.shared.isAvailable)",
            "glassPitchPt: " + [GlassSurface.dashboard, .entry, .list, .carousel, .grid].compactMap { s in
                s.spec.map { "\(s)=\(String(format: "%.2f", GlassGeometry.current.pitchPoints($0)))" } }.joined(separator: " "),
            "minWindow=\(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.sizeRestrictions?.minimumSize }.first.map { "\(Int($0.width))x\(Int($0.height))" } ?? "none")",
        ]
        for l in lines { NSLog("[MacReport] %@", l) }
    }

    /// C7 — `-ForceOrientation portrait|upsideDown|landscapeLeft|landscapeRight` (+ `-ForceOrientationAfter <s>`,
    /// default 6): turn the iPad interface after the app is up (a real mid-session rotation, not a launch in landscape),
    /// so the four-orientation stills run headlessly. Logs `[Orientation] <name> → <interfaceOrientation>`.
    @MainActor static func forceOrientationIfAsked() {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: "ForceOrientation"), !name.isEmpty else { return }
        let masks: [String: UIInterfaceOrientationMask] = ["portrait": .portrait, "upsideDown": .portraitUpsideDown,
                                                            "landscapeLeft": .landscapeLeft, "landscapeRight": .landscapeRight]
        guard let mask = masks[name] else { NSLog("[Orientation] unknown %@", name); return }
        let after = d.object(forKey: "ForceOrientationAfter") == nil ? 6 : d.double(forKey: "ForceOrientationAfter")
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { NSLog("[Orientation] %@ failed: %@", name, "\($0)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                NSLog("[Orientation] %@ → %ld bounds=%@", name, scene.effectiveGeometry.interfaceOrientation.rawValue,
                      "\(scene.effectiveGeometry.coordinateSpace.bounds.size)")
            }
        }
    }

    /// `-MacSnapshot <name>` (+ `-MacSnapshotAfter <s>`, default 12) — the key window drawn in-process to
    /// `<tmp>/macshots/<name>.png` (inside the sandbox container), logged as `[MacSnapshot] <path>`. Works with the
    /// screen locked, where `screencapture` returns black.
    @MainActor static func snapshotIfAsked() {
        let d = UserDefaults.standard
        guard let name = d.string(forKey: "MacSnapshot"), !name.isEmpty else { return }
        let after = d.object(forKey: "MacSnapshotAfter") == nil ? 12 : d.double(forKey: "MacSnapshotAfter")
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { snapshot(name) }
        // Hero theme fix · 5 — a second still of the same launch (`-MacSnapshotAgainAfter <s>` → `<name>-2.png`): the
        // before / after of the late-file proof.
        if d.object(forKey: "MacSnapshotAgainAfter") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + d.double(forKey: "MacSnapshotAgainAfter")) { snapshot(name + "-2") }
        }
    }

    /// The window (and each sheet) drawn in-process to `<tmp>/macshots/<name>.png`; returns the main image's path.
    @discardableResult @MainActor static func snapshot(_ name: String) -> String? {
        do {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            guard let w = windows.first(where: \.isKeyWindow) ?? windows.max(by: { $0.bounds.width < $1.bounds.width }) else {
                NSLog("[MacSnapshot] no window"); return nil
            }
            for win in windows {
                var chain: [String] = []; var vc = win.rootViewController?.presentedViewController
                while let v = vc { chain.append("\(type(of: v)) inWindow=\(v.view.window === win) frame=\(v.view.frame)"); vc = v.presentedViewController }
                NSLog("[MacSnapshot] window %@ level=%.0f hidden=%d key=%d frame=%@ presented=%@", "\(type(of: win))", win.windowLevel.rawValue,
                      win.isHidden ? 1 : 0, win.isKeyWindow ? 1 : 0, "\(win.frame)", chain.joined(separator: " → "))
            }
            // Every window of the scene, bottom to top (the lock/tuner windows and sheets sit in their own windows).
            let format = UIGraphicsImageRendererFormat(); format.scale = w.screen.scale
            var img = UIGraphicsImageRenderer(bounds: w.bounds, format: format).image { _ in
                for win in windows.sorted(by: { $0.windowLevel < $1.windowLevel }) where !win.isHidden {
                    win.drawHierarchy(in: win.frame, afterScreenUpdates: true)
                }
            }
            #if targetEnvironment(macCatalyst)
            // Mac batch D1 — the toolbar is AppKit's (outside the UIWindow's render): the UIWindow runs under it (its top
            // safe area, 52 pt, is the toolbar), so its two hosted items are drawn OVER that band, after three grey dots
            // where the window buttons sit. A composite, for stills. E1: the title bar is transparent, so the band itself
            // (the sidebar's ground, `MacToolbarBand`) is the window's own render; the leading item sits where AppKit
            // measured it (`MacLayout.toolbarLeadingX`).
            let hosts = MacToolbarController.shared.hosts
            if let lead = hosts[MacToolbarController.leadingID]?.view, let trail = hosts[MacToolbarController.trailingID]?.view {
                let band: CGFloat = w.safeAreaInsets.top > 0 ? w.safeAreaInsets.top : 52, content = img
                let leadX = MacLayout.shared.toolbarLeadingX
                img = UIGraphicsImageRenderer(bounds: CGRect(x: 0, y: 0, width: w.bounds.width, height: w.bounds.height),
                                              format: format).image { ctx in
                    content.draw(at: .zero)
                    UIColor(white: 0.5, alpha: 0.6).setFill()
                    for k in 0..<3 { ctx.cgContext.fillEllipse(in: CGRect(x: 20 + CGFloat(k) * 20, y: band / 2 - 6, width: 12, height: 12)) }
                    lead.drawHierarchy(in: CGRect(x: leadX, y: (band - lead.bounds.height) / 2, width: lead.bounds.width,
                                                  height: lead.bounds.height), afterScreenUpdates: true)
                    trail.drawHierarchy(in: CGRect(x: w.bounds.width - trail.bounds.width - 10, y: (band - trail.bounds.height) / 2,
                                                   width: trail.bounds.width, height: trail.bounds.height), afterScreenUpdates: true)
                }
            }
            #endif
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(name).png")
            // Catalyst hosts a sheet outside the UIWindow (its view isn't in `win`), so each presented controller is
            // drawn on its own: `<name>-sheet1.png`, … (written first; the main image's log line is the "done" signal).
            var k = 0, vc = w.rootViewController?.presentedViewController
            while let v = vc {
                k += 1
                let sheet = UIGraphicsImageRenderer(bounds: v.view.bounds, format: format).image { _ in
                    // false: forcing an update re-runs the detached sheet's SwiftUI body outside its environment
                    // (Settings → "No Observable object of type CorpusStore"); the last drawn frame is what we want.
                    v.view.drawHierarchy(in: v.view.bounds, afterScreenUpdates: false)
                }
                let su = dir.appendingPathComponent("\(name)-sheet\(k).png")
                try? sheet.pngData()?.write(to: su); NSLog("[MacSnapshot] sheet %@ %@", "\(type(of: v))", su.path)
                vc = v.presentedViewController
            }
            do { try img.pngData()?.write(to: url); NSLog("[MacSnapshot] %@", url.path); return url.path }
            catch { NSLog("[MacSnapshot] write failed: %@", "\(error)"); return nil }
        }
    }
}
#endif

/// A collection's colour: the one the user chose (Mac batch E6, `chosen` = its hex), else "Automatic" — a stable slot
/// of the region palette, from its id.
enum CollectionDot {
    static func color(_ id: String, light: Bool, chosen: String? = nil) -> Color {
        if let chosen, let c = CollectionColors.uiColor(chosen) { return Color(uiColor: c) }
        return automatic(id, light: light)
    }

    static func automatic(_ id: String, light: Bool) -> Color {
        let slots = RegionPalette.currentHex(isLight: light).count
        let h = id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Color(uiColor: RegionPalette.color(isLight: light, slot: Int(h % UInt32(max(slots, 1)))))
    }
}
