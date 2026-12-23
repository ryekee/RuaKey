import CoreGraphics
import Foundation

/// Logical stage dimensions shared by the floating panel framing and WebGL viewport aspect ratio.
enum TypingCompanionDesk {
    static let size = CGSize(width: 320, height: 230)
}

/// Abstract, privacy-safe companion inputs.
/// Neither key labels/characters nor raw screen coordinates exist in these types.
enum TypingCompanionMotion {
    enum Target: Equatable {
        case key(index: Int)
        case trackpad
    }
}

/// Discrete commands forwarded from Swift to the BuddyScene JS engine (`window.ruaBuddy`).
enum TypingCompanionCommand: Equatable {
    case pressKey(Int)
    case trackpad
    case pointer(dx: Double, dy: Double)
}
