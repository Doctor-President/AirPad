import SwiftUI

/// Empty-state overlay shown when the corpus has no nodes.
/// Renders centered prompt + animated arrow over the global isometric grid.
struct EmptyStateOverlay: View {
    @Environment(\.appBodyFont) private var appFont   // 1.1-A type pass

    private let kleinBlue = Color(red: 0, green: 0.184, blue: 0.655)

    var body: some View {
        VStack(spacing: 10) {
            // Light-mode convergence — adaptive ink (was hardcoded `.white`,
            // illegible on the cream map in light). Opacity ratios preserved.
            Text("I haven't any idea(s).")
                .font(appFont.font(size: 20, relativeTo: .title3))
                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
            Text("Add one!")
                .font(appFont.font(size: 20, relativeTo: .title3))
                .foregroundStyle(AppearancePalette.ink.opacity(0.35))

            ArrowToAddButton(color: kleinBlue.opacity(0.55))
                .frame(width: 72, height: 72)
                .offset(x: 16, y: 8)
        }
    }
}

// MARK: - Library presence: the library is still opening

/// Library presence (2026-12-16) — what an empty place shows while the library is still being read at launch
/// (`CorpusStore.libraryOpening`), in place of its "nothing here" state: entries on the device are never shown as
/// absent. Faded in after 0.6 s, so a quick open (the Mac's ~0.6 s from window to entries) shows a calm, empty page
/// instead of a flash of words; a slow one (a large library, iCloud) says what is happening.
struct LibraryOpeningNote: View {
    var compact = false
    /// How long an open takes before it's worth saying so (the launch hand-off mounts it at that moment and passes 0).
    var delay: Duration = .milliseconds(600)
    @Environment(\.appBodyFont) private var appFont
    @State private var shown = false

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Opening your library…")
                .font(appFont.font(size: compact ? 14 : 17, weight: compact ? .regular : .medium))
                .foregroundStyle(AppearancePalette.ink.opacity(0.45))
        }
        .frame(maxWidth: compact ? nil : .infinity, maxHeight: compact ? nil : .infinity,
               alignment: compact ? .leading : .center)
        .padding(.vertical, compact ? 8 : 0)
        .opacity(shown ? 1 : 0)
        .task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            withAnimation(.easeIn(duration: 0.25)) { shown = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("libraryOpening")
    }
}

// MARK: - Curved arrow

private struct ArrowToAddButton: View {
    let color: Color
    @State private var phase: CGFloat = 0

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height

            var path = Path()
            path.move(to: CGPoint(x: w * 0.08, y: h * 0.08))
            path.addCurve(
                to: CGPoint(x: w * 0.88, y: h * 0.88),
                control1: CGPoint(x: w * 0.08, y: h * 0.75),
                control2: CGPoint(x: w * 0.60, y: h * 0.88)
            )
            context.stroke(path, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round,
                                              dash: [6, 4], dashPhase: phase))

            var arrow = Path()
            arrow.move(to: CGPoint(x: w * 0.72, y: h * 0.84))
            arrow.addLine(to: CGPoint(x: w * 0.88, y: h * 0.88))
            arrow.addLine(to: CGPoint(x: w * 0.84, y: h * 0.72))
            context.stroke(arrow, with: .color(color),
                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                phase = -20
            }
        }
    }
}

#Preview {
    ZStack {
        AppearancePalette.mapBackground(dark: true)
        EmptyStateOverlay()
    }
    .ignoresSafeArea()
}
