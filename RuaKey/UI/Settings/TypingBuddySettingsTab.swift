import SwiftUI

struct TypingBuddySettingsTab: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        settingsGroup(String(localized: "Typing Buddy")) {
            settingsRow(String(localized: "Show on desktop")) {
                settingsToggle($app.typingCompanionEnabled)
                    .accessibilityLabel("Show on desktop")
            }
            TypingBuddyMotionPreview(layout: KBLayouts.layout(app.heatmapLayout))
            settingsRow(String(localized: "Keyboard layout"), last: !app.typingCompanionEnabled) {
                RKSegmented(selection: $app.heatmapLayout,
                            options: KBLayouts.all.map { ($0.id, $0.name) })
            }
            if app.typingCompanionEnabled {
                settingsRow(String(localized: "Position")) {
                    SettingsScreenPositionPicker(selection: $app.typingCompanionCorner)
                }
                settingsRow(String(localized: "Auto-hide")) {
                    OverlayAutoHideSlider(seconds: $app.typingCompanionAutoHideSeconds)
                }
                settingsRow(String(localized: "Dodge the cursor")) {
                    settingsToggle($app.typingCompanionDodgeCursor)
                        .accessibilityLabel("Dodge the cursor")
                }
                settingsRow(String(localized: "Hide in full-screen apps"), last: true) {
                    settingsToggle($app.typingCompanionHideInFullScreen)
                        .accessibilityLabel("Hide in full-screen apps")
                }
            }
        }
    }
}

private struct TypingBuddyMotionPreview: View {
    let layout: KBLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var request: UUID?
    @State private var animator: TypingCompanionAnimator

    init(layout: KBLayout) {
        self.layout = layout
        _animator = State(initialValue: TypingCompanionAnimator(layout: layout))
    }

    var body: some View {
        VStack(spacing: 12) {
            TypingCompanionScene(animator: animator, showsStaticFallback: false)
                .frame(height: 182)
                .help("The keyboard follows the layout you select in Heatmap.")
                .accessibilityHidden(true)
            Button {
                request = UUID()
            } label: {
                Label {
                    Text("Play motion")
                } icon: {
                    RKIcon(name: "play.fill", size: 11, color: RKColor.textPrimary)
                }
                    .font(RKFont.mono(11))
                    .foregroundStyle(RKColor.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .rkRowHover(lit: true)
            }
            .buttonStyle(OptionHoverStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(RKColor.base)
        .overlay(alignment: .bottom) { Rectangle().fill(RKColor.separator).frame(height: 1) }
        .onAppear {
            animator.setLayout(layout)
            animator.setReduceMotion(reduceMotion)
            animator.setVisible(true)
        }
        .onDisappear {
            request = nil
            animator.setVisible(false)
        }
        .onChange(of: layout.id) {
            request = nil
            animator.setLayout(layout)
        }
        .onChange(of: reduceMotion) { _, reduced in
            animator.setReduceMotion(reduced)
        }
        .task(id: request) {
            guard let request else { return }
            await play(request)
        }
    }

    @MainActor
    private func play(_ currentRequest: UUID) async {
        animator.setVisible(true)
        defer {
            if request == currentRequest { request = nil }
        }
        do {
            // Feed the preview directly. This input never reaches the monitor or the statistics.
            for usage: UInt32 in [0x04, 0x13, 0x16, 0x12, 0x08, 0x2C] {
                try Task.checkCancellation()
                animator.pressKey(page: 0x07, usage: usage)
                try await Task.sleep(for: .milliseconds(125))
            }
            try await Task.sleep(for: .milliseconds(350))
            animator.press(.trackpad)
            animator.lookToward(CGVector(dx: 0.85, dy: -0.85))
            try await Task.sleep(for: .milliseconds(550))
            animator.lookToward(CGVector(dx: -0.8, dy: -0.35))
            try await Task.sleep(for: .milliseconds(1200))
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected Buddy demo playback error: \(error)")
        }
    }
}
