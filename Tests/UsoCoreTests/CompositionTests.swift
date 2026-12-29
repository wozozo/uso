import Foundation
import Testing
@testable import UsoCore

private func composition() throws -> Composition {
    let url = URL(fileURLWithPath: ".uso/engine/crates/mitsume-core/data/romaji.tsv")
    return Composition(romaji: try Romaji(url: url))
}

@Test(arguments: ["konnichiha": "こんにちは", "konnnichiha": "こんにちは", "gakkou": "がっこう",
                  "henkannuindou": "へんかんういんどう", "henkannnuindou": "へんかんぬいんどう",
                  "henkan'uindou": "へんかんういんどう", "henkannwindou": "へんかんうぃんどう",
                  "shinbun": "しんぶん", "nyuuryoku": "にゅうりょく", "kin'youbi.": "きんようび。"])
func kana(keys: String, expected: String) throws {
    var input = try composition()
    for key in keys { input.append(String(key)) }
    #expect(input.commit() == expected)
    #expect(input.isEmpty)
}

@Test func editing() throws {
    var input = try composition()
    input.append("kyouh")
    input.backspace()
    input.convert { _ in ["今日", "京", "今日"] }
    #expect(input.candidates == ["今日", "京", "きょう", "キョウ"])
    let revision = input.revision
    input.apply(.katakana)
    input.preview("今日", revision: revision)
    #expect(input.marked == "キョウ" && !input.converting)
    input.apply(.hiragana)
    #expect(input.marked == "きょう")
    input.convert { _ in ["今日", "京"] }
    input.select(-1)
    #expect(input.marked == "キョウ")
    input.select(input.index + 1)
    #expect(input.marked == "今日")
    input.select(input.index + 1)
    #expect(input.marked == "京")
    input.backspace()
    #expect(input.marked == "きょう")
    input.convert(blocked: ["キョウ"]) { _ in ["今日", "京", "郷", "鏡", "杏", "橋", "境", "興"] }
    #expect(!input.candidates.contains("キョウ"))
    input.select(8)
    #expect(input.candidateIndex(number: 1) == 8 && input.candidateIndex(number: 2) == nil)
    input.cancel()
    input.cancel()
    #expect(input.isEmpty)
    input.append("si")
    input.editClause(.previous) { _ in ["市"] }
    input.apply(.roman)
    #expect(input.commit() == "si")
}

@Test func clauses() throws {
    var input = try composition()
    input.append("kyouhatenki")
    input.convert { _ in ["今日は天気"] }
    let lookup = { (s: String) in ["きょう": ["今日", "京"], "きょうは": ["今日は"],
                                   "てんき": ["天気", "転記"]][s] ?? [s] }
    input.editClause(.shrink, using: lookup)
    #expect(input.reading == "きょう" && input.marked == "今日はてんき")
    input.select(1)
    input.editClause(.next, using: lookup)
    #expect(input.selections.map(\.text) == ["京"])
    #expect(input.marked == "京はてんき" && input.clauseRange == NSRange(location: 1, length: 4))
    input.editClause(.previous, using: lookup)
    input.editClause(.expand, using: lookup)
    #expect(input.selections.isEmpty)
    #expect(input.marked == "今日は天気")
    input.editClause(.next, using: lookup)
    input.select(1)
    input.editClause(.previous, using: lookup)
    #expect(input.selections.map(\.text) == ["転記"])
    #expect(input.commit() == "今日は転記")
    #expect(Composition.reading(for: "変換") == "へんかん")
    #expect(Composition.wordRange(in: "🍎変換", caret: 3) == NSRange(location: 2, length: 2))
    input.append("kyou")
    input.editClause(.shrink, using: lookup)
    input.editClause(.expand, using: lookup)
    #expect(input.marked == "今日")
    input.cancel()
    #expect(input.marked == "きょう" && input.clauseRange == nil)
}

@Test func nano() throws {
    let engine = try Mitsume(path: ".uso/models/nano")
    var input = try composition()
    for (left, expected) in [("服を", "着る"), ("髪を", "切る")] {
        engine.resetLive()
        #expect(try engine.convert("きる", context: left, live: true).first == expected)
    }
    engine.resetLive()
    let dictionary = try ExactLexicon(url: URL(fileURLWithPath: ".uso/models/nano/lexicon.dict"))
    let matches = dictionary.lookup("こうせい")
    #expect(matches.count == 89 && matches.contains("更正") && matches.contains("鋼製"))
    #expect(Set(engine.lookup("こうせい")) == Set(matches))
    #expect(engine.typed("swift", reading: "sうぃft").contains("Swift"))
    #expect(engine.typed("swift", reading: "すし").isEmpty)
    input.append("macdetukau")
    let keys = try #require(input.typedKeys)
    #expect(engine.typed(keys, reading: input.reading).contains("Macで使う"))
    let mixed = try #require(engine.begin(input.reading, text: "Macで使う", keys: keys))
    #expect(engine.edit(mixed, selected: "", action: .previous)?.focusedReading == "まc")
    let expandedMixed = try #require(engine.edit(mixed, selected: "Mac", action: .expand))
    #expect(expandedMixed.clauses.map { $0[0] } == ["まcで", "つかう"])
    input.clear()
    #expect(engine.setWords(["うそてすと": "Uso試験"]) == 1)
    #expect(try engine.convert("うそてすとをつかう", live: true).first == "Uso試験を使う")
    #expect(engine.setWords([:]) == 0)
    #expect(try !engine.convert("うそてすとをつかう", live: true).contains("Uso試験を使う"))
    input.append("kyouhatenki")
    let edit = try #require(engine.begin(input.reading, text: "今日は天気"))
    for (action, reading) in [(Composition.ClauseEdit.expand, "きょうは"), (.shrink, "きょう"), (.next, "は"), (.previous, "きょう")] {
        let snapshot = try #require(engine.edit(edit, selected: input.editingText, action: action))
        let applied = input.applyNative(snapshot, preferences: Preferences())
        #expect(applied)
        #expect(input.reading == reading)
        if action == .shrink { input.select(try #require(input.candidates.firstIndex(of: "京"))) }
    }
    #expect(input.selections.first?.text == "京")
    #expect(input.commit() == "京は天気")
    #expect(dictionary.lookup("なおき").contains("尚紀"))
    #expect(dictionary.lookup("ありえないよみですあいうえおあいうえお").isEmpty)
    #expect(try engine.convert("こうしょう", live: true, limit: 12).count == 12)
    engine.resetLive()
    let expanded = try engine.convert("こうしょう", limit: 32)
    #expect(expanded.contains("公証") && expanded.contains("考証"))
    input.append("kyouhaiitenkidesune")
    input.convert { (try? engine.convert($0)) ?? [] }
    #expect(input.commit() == "今日はいい天気ですね")
    for key in "hennkannuinndou" {
        input.append(String(key))
        if let reading = input.liveReading, let first = try engine.convert(reading, live: true).first {
            input.preview(first, revision: input.revision)
        }
    }
    #expect(input.marked == "変換ウインドウ")
    input.convert { (try? engine.convert($0)) ?? [] }
    #expect(input.commit() == "変換ウインドウ")
    for (keys, expected) in [("6madezenbujissoushite", "6まで全部実装して"),
                             ("APIwojissousuru", "APIを実装する"),
                             ("kyou#tenkid", "今日#天気d")] {
        engine.resetLive()
        input.append(keys)
        let reading = try #require(input.liveReading)
        let result = try #require(engine.convert(reading, live: true, limit: 12).first)
        input.preview(result, revision: input.revision)
        #expect(input.commit() == expected)
    }
}

@Test func inputModeRegistration() throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: "Info.plist"))
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    let component = try #require(plist?["ComponentInputModeDict"] as? [String: Any])
    let modes = try #require(component["tsInputModeListKey"] as? [String: [String: Any]])
    let visible = try #require(component["tsVisibleInputModeOrderedArrayKey"] as? [String])
    for (name, shortcut) in [("Japanese", 1), ("Roman", 3)] {
        let id = "com.github.wozozo.inputmethod.Uso." + name
        for locale in ["ja", "en"] {
            let path = "Resources/\(locale).lproj/InfoPlist.strings"
            let strings = try Data(contentsOf: URL(fileURLWithPath: path))
            let names = try PropertyListSerialization.propertyList(from: strings, format: nil) as? [String: String]
            #expect(names?[id]?.contains("Uso") == true)
        }
        let icon = "Uso\(name).tiff"
        for role in ["Menu", "AlternateMenu", "Palette"] {
            #expect(modes[id]?["tsInputMode\(role)IconFileKey"] as? String == icon)
        }
        #expect(FileManager.default.fileExists(atPath: "Resources/" + icon))
        #expect(visible.contains(id))
        #expect(modes[id]?["tsInputModeJISKeyboardShortcutKey"] as? Int == shortcut)
        #expect(modes[id]?["TISInputSourceID"] as? String == "com.github.wozozo.inputmethod.Uso." + name)
    }
}

@Test func mixedInput() throws {
    var input = try composition()
    input.switchMode(ascii: true)
    #expect(input.direct)
    input.switchMode(ascii: false)
    input.append("konnichiha")
    input.switchMode(ascii: true)
    input.switchMode(ascii: true)
    #expect(!input.direct)
    input.append("konnichiha")
    input.switchMode(ascii: false)
    input.append("konnichiha")
    input.apply(.halfKatakana)
    #expect(input.marked == "こんにちはkonnichihaｺﾝﾆﾁﾊ")
    input.apply(.fullRoman)
    #expect(input.marked == "こんにちはkonnichihaｋｏｎｎｉｃｈｉｈａ")
    input.apply(.roman)
    #expect(input.marked == "こんにちはkonnichihakonnichiha")
    input.cancel()
    #expect(input.marked == "こんにちはkonnichihaこんにちは")
    #expect(input.commit() == "こんにちはkonnichihaこんにちは")
    input.append("kyou")
    input.convert { _ in ["今日"] }
    input.switchMode(ascii: true)
    input.append("GitHub!")
    #expect(input.liveReading == nil)
    input.switchMode(ascii: false)
    input.append("wotukau")
    input.convert { _ in ["を使う"] }
    #expect(input.commit() == "今日GitHub!を使う")
}

@Test func liveUpdate() throws {
    var input = try composition()
    input.append("kyou")
    let old = input.revision
    input.preview("今日", revision: old)
    input.append("ha")
    #expect(input.marked == "今日は")
    input.preview("京", revision: old)
    #expect(input.marked == "今日は")
    input.cancel()
    #expect(input.marked == "きょうは")
    let current = input.revision
    #expect(input.commit() == "きょうは")
    input.append("kyouha")
    input.preview("今日は", revision: current)
    #expect(input.marked == "きょうは")
    input.append("tenkisy")
    #expect(input.liveReading == "きょうはてんき")
    input.preview("今日は天気", revision: input.revision)
    #expect(input.marked == "今日は天気sy")
    input.append("a")
    #expect(input.marked == "今日は天気しゃ")
    input.clear()
    input.append("niho")
    input.preview("仁保", revision: input.revision)
    input.append("n")
    #expect(input.liveReading == nil)
    #expect(input.commit() == "にほん")
    input.append("123#API")
    #expect(input.liveReading == nil)
}

@Test func typoProtection() throws {
    var input = try composition()
    input.append("hensyuusru")
    #expect(input.correction == "へんしゅうする")
    input.preview("編集する", revision: input.revision, corrected: true)
    #expect(input.marked == "編集する")
    input.cancel()
    #expect(input.marked == "へんしゅうsる")
    #expect(input.correction == nil)
    input.cancel()
    input.append("ohyaou")
    #expect(input.correction == "おはよう")
    for (keys, expected) in ["konnichia": "こんにちは", "dedu": "です",
                             "arigtaougozaimasu": "ありがとうございます", "yorosihku": "よろしく",
                             "onegaisimsau": "おねがいします",
                             "kakuninsru": "かくにんする", "henaknsuru": "へんかんする",
                             "kyouhaiitenkideu": "きょうはいいてんきです",
                             "kudazai": "ください", "arigatougozaimashit": "ありがとうございました"] {
        var other = try composition()
        other.append(keys)
        if keys == "arigatougozaimashit" { #expect(other.correction(automatic: true) == nil) }
        else { #expect(other.correction(automatic: true) == expected) }
        #expect(other.correction == expected, "\(keys) → \(other.correction ?? "nil")")
    }
    for keys in ["arigatouu", "github.com", "abc123", "sugoiii", "suru", "deru", "siru", "mazu", "matsu", "deau", "sueru", "hirune", "konnichiwa",
                 "arigatougozaimasu", "yorosiku", "konnnichiha", "GitHub", "shimasu", "sugoku", "suruwa"] {
        var other = try composition()
        other.append(keys)
        #expect(other.correction == nil, "\(keys) → \(other.correction ?? "nil")")
    }
    input.switchMode(ascii: true)
    input.append("hensyuusru")
    #expect(input.correction == nil)
}

@Test func learning() throws {
    var prefs = Preferences()
    prefs.learning = true
    prefs.automatic = true
    let key = "へんしゅうsる"
    for _ in 0..<2 { prefs.learn(key, "編集する", typo: true) }
    #expect(prefs.automaticChoice(key) == nil)
    prefs.learn(key, "編集する", typo: true)
    #expect(prefs.automaticChoice(key) == "編集する")
    prefs.reject(key, "編修する")
    #expect(prefs.automaticChoice(key) == "編集する")
    prefs.reject(key, "編集する")
    #expect(prefs.automaticChoice(key) == nil)
    prefs.fixed["きょう"] = "京"
    prefs.blocked["きょう"] = ["教"]
    #expect(prefs.rank(["今日", "教"], for: "きょう") == ["京", "今日"])
    for i in 0..<256 {
        prefs.learn(String(UnicodeScalar(0x3041 + i / 16)!) + String(UnicodeScalar(0x3041 + i % 16)!), "語", typo: false)
    }
    prefs.learn("しんき", "新規", typo: false)
    #expect(prefs.learned.count == 256 && prefs.learned["しんき"]?.text == "新規")
    let copy = try PropertyListDecoder().decode(Preferences.self, from: PropertyListEncoder().encode(prefs))
    #expect(copy.fixed == prefs.fixed)
}
