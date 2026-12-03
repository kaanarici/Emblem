import SwiftUI

enum EmblemHaptic {
    static let select = SensoryFeedback.selection
    static let toggle = SensoryFeedback.impact(weight: .light)
    static let increase = SensoryFeedback.increase
    static let decrease = SensoryFeedback.decrease
    static let listenStart = SensoryFeedback.impact(weight: .medium)
    static let listenLock = SensoryFeedback.impact(weight: .light)
    static let listenStop = SensoryFeedback.impact(flexibility: .soft, intensity: 0.7)
    static let sidebar = SensoryFeedback.impact(weight: .light, intensity: 0.6)
    static let send = SensoryFeedback.impact(weight: .light)
    static let saved = SensoryFeedback.success
    static let removed = SensoryFeedback.impact(weight: .light)
    static let copied = SensoryFeedback.success
    static let allCorrect = SensoryFeedback.success
    static let needsAnswer = SensoryFeedback.warning
    static let failed = SensoryFeedback.error
    static let stretchCollide = SensoryFeedback.impact(weight: .medium)
    static let stretchWall = SensoryFeedback.impact(flexibility: .rigid, intensity: 0.8)
}
