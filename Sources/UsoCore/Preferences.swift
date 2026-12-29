import Foundation
import CryptoKit

package struct Preferences: Codable, Sendable, Equatable {
    package struct Choice: Codable, Sendable, Equatable {
        package let text: String
        package let typo: Bool
        package var count: Int
        var lastUsed: Date?
        package var edit: String?
    }

    package var live = true
    package var delay = 120
    // Older property lists have no entry for the second pass.
    private var nagamochi: Bool?
    package var contextSuggestions: Bool {
        get { nagamochi ?? true }
        set { nagamochi = newValue }
    }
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

    // Unqualified keys remain readable as sentence-initial choices after migration.
    private func key(_ reading: String, context: String) -> String {
        guard !context.isEmpty else { return reading }
        let digest = SHA256.hash(data: Data(context.suffix(4).utf8))
        return reading + ":" + Data(digest.prefix(8)).base64EncodedString()
    }

    package func editBonus(_ edit: String) -> Int {
        guard learning else { return 0 }
        let count = learned.values.filter { $0.typo && $0.edit == edit }.reduce(0) { $0 + $1.count }
        return count >= 3 ? 1500 : 0
    }

    package func rank(_ words: [String], for reading: String, context: String = "") -> [String] {
        let choice = learning ? learned[key(reading, context: context)] : nil
        let preferred = fixed[reading] ?? (choice?.typo == false ? choice?.text : nil)
        var result = words.filter { blocked[reading]?.contains($0) != true && $0 != preferred }
        if let preferred, blocked[reading]?.contains(preferred) != true {
            result.insert(preferred, at: 0)
        }
        return result
    }

    package mutating func learn(_ reading: String, _ text: String, typo: Bool, context: String = "", edit: String? = nil) {
        guard learning, fixed[reading] == nil, !reading.isEmpty, reading.count <= 48, text.count <= 64,
              reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" || (typo && $0.isLowercase) }),
              blocked[reading]?.contains(text) != true else { return }
        let reading = key(reading, context: context)
        if learned[reading]?.text == text && learned[reading]?.typo == typo && learned[reading]?.edit == edit {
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
            learned[reading] = Choice(text: text, typo: typo, count: 1, lastUsed: Date(), edit: edit)
        }
    }

    package func automaticChoice(_ reading: String, context: String = "") -> String? {
        guard learning, automatic, suggestions, fixed[reading] == nil,
              let choice = learned[key(reading, context: context)], choice.typo, choice.edit == nil, choice.count >= 3,
              blocked[reading]?.contains(choice.text) != true else { return nil }
        return choice.text
    }

    package mutating func reject(_ reading: String, _ text: String) {
        learned = learned.filter { key, choice in
            choice.text != text || (key != reading && !key.hasPrefix(reading + ":"))
        }
        blocked[reading, default: []].insert(text)
    }
}
