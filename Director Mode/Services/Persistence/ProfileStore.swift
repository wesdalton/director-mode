import Foundation
import Observation

/// Nonsecret local profile and preferences (§10.2 LocalProfile). Normal app backup is acceptable here.
@MainActor
@Observable
final class ProfileStore {
    private let defaults: UserDefaults
    static let onboardingVersion = 1

    var name: String? { didSet { defaults.set(name, forKey: "profile.name") } }
    var defaultRole: SessionRole { didSet { defaults.set(defaultRole.rawValue, forKey: "profile.defaultRole") } }
    var saveDestination: SaveDestination { didSet { defaults.set(saveDestination.rawValue, forKey: "profile.saveDestination") } }
    var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "profile.haptics") } }
    var teachingSeenVersion: Int { didSet { defaults.set(teachingSeenVersion, forKey: "profile.teachingSeen") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        name = defaults.string(forKey: "profile.name")
        defaultRole = SessionRole(rawValue: defaults.string(forKey: "profile.defaultRole") ?? "") ?? .subject
        saveDestination = SaveDestination(rawValue: defaults.string(forKey: "profile.saveDestination") ?? "") ?? .bothPhones
        hapticsEnabled = defaults.object(forKey: "profile.haptics") as? Bool ?? true
        teachingSeenVersion = defaults.integer(forKey: "profile.teachingSeen")
    }

    var needsOnboarding: Bool { name == nil }
    var displayName: String { name ?? "You" }
    var shouldShowTeaching: Bool { teachingSeenVersion < Self.onboardingVersion }
}
