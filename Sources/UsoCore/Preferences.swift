import Foundation

package struct Preferences: Codable, Sendable, Equatable {
    package struct Choice: Codable, Sendable, Equatable {
        package let text: String
        package let typo: Bool
        package var count: Int
        var lastUsed: Date?
    }

    package var live = true
    package var delay = 45
    package var suggestions = true
    package var learning = false
    package var automatic = false
    package var fixed: [String: String] = [:]
    package var blocked: [String: Set<String>] = [:]
    package var learned: [String: Choice] = [:]

    package init() {}

    package static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "preferences"),
              let prefs = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
        return prefs
    }

    package func save() {
        if let data = try? PropertyListEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "preferences")
        }
    }

    package func rank(_ words: [String], for reading: String) -> [String] {
        let choice = learning ? learned[reading] : nil
        let preferred = fixed[reading] ?? (choice?.typo == false ? choice?.text : nil)
        var result = words.filter { blocked[reading]?.contains($0) != true && $0 != preferred }
        if let preferred, blocked[reading]?.contains(preferred) != true {
            result.insert(preferred, at: 0)
        }
        return result
    }

    package mutating func learn(_ reading: String, _ text: String, typo: Bool) {
        guard learning, !reading.isEmpty, reading.count <= 48,
              reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" || (typo && $0.isLowercase) }),
              blocked[reading]?.contains(text) != true else { return }
        if learned[reading]?.text == text && learned[reading]?.typo == typo {
            learned[reading]?.count += 1
            learned[reading]?.lastUsed = Date()
        } else {
            if learned[reading] == nil, learned.count >= 256,
               let oldest = learned.min(by: {
                   ($0.value.lastUsed ?? .distantPast, $0.value.count, $0.key) <
                   ($1.value.lastUsed ?? .distantPast, $1.value.count, $1.key)
               }) {
                learned.removeValue(forKey: oldest.key)
            }
            learned[reading] = Choice(text: text, typo: typo, count: 1, lastUsed: Date())
        }
    }

    package func automaticChoice(_ reading: String) -> String? {
        guard learning, automatic, suggestions, fixed[reading] == nil,
              let choice = learned[reading], choice.typo, choice.count >= 3,
              blocked[reading]?.contains(choice.text) != true else { return nil }
        return choice.text
    }

    package mutating func reject(_ reading: String, _ text: String) {
        if learned[reading]?.text == text { learned.removeValue(forKey: reading) }
        blocked[reading, default: []].insert(text)
    }
}
