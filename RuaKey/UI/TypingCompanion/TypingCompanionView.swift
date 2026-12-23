import SwiftUI

struct TypingCompanionView: View {
    let animator: TypingCompanionAnimator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TypingCompanionScene(animator: animator)
            .onChange(of: reduceMotion, initial: true) { _, reduced in
                animator.setReduceMotion(reduced)
            }
    }
}

/// Full-stage 3D companion scene (Shiba + 3D keyboard + Magic Trackpad rendered together in WebGL).
struct TypingCompanionScene: View {
    let animator: TypingCompanionAnimator
    var showsStaticFallback = true

    var body: some View {
        ShibaThreeView(animator: animator, showsStaticFallback: showsStaticFallback)
            .aspectRatio(TypingCompanionDesk.size, contentMode: .fit)
            .accessibilityHidden(true)
    }
}
