import Foundation
import Testing
@testable import UsoCore

private func composition() throws -> Composition {
    let url = URL(fileURLWithPath: ".uso/engine/crates/mitsume-core/data/romaji.tsv")
    return Composition(romaji: try Romaji(url: url))
}

@Test(arguments: ["konnichiha": "こんにちは", "konnnichiha": "こんにちは", "gakkou": "がっこう",
                  "ninniku": "にんにく", "henkannuindou": "へんかんういんどう", "henkannnuindou": "へんかんぬいんどう",
                  "henkan'uindou": "へんかんういんどう", "henkannwindou": "へんかんうぃんどう",
                  "shinbun": "しんぶん", "nyuuryoku": "にゅうりょく", "kin'youbi.": "きんようび。"])
func kana(keys: String, expected: String) throws {
    var input = try composition()
    for key in keys { input.append(String(key)) }
    if keys.contains("nnn") || keys.contains("'") { #expect(input.alternativeReadings.isEmpty) }
    #expect(input.commit() == expected)
    #expect(input.isEmpty)
}

@Test func editing() throws {
    var input = try composition()
    for (keys, remaining) in [("ka", ""), ("sushi", "す"), ("ky", "k"), ("kya", "き"), ("kwi", "kう"),
                              ("gakka", "がっ"), ("gakk", "がっ"), ("kank", "かん"), ("kann", "か"),
                              ("konnichi", "こんに"), ("Kyou", "きょ"), ("APIka", "API")] {
        input.append(keys)
        input.backspace()
        #expect(input.marked == remaining)
        input.clear()
    }
    input.append("kank")
    input.backspace()
    input.append("a")
    #expect(input.marked == "かんあ" && input.typedKeys != nil)
    input.clear()
    input.append("konohennika")
    input.resolve("このへんいか")
    input.preview("この辺以下", revision: input.revision)
    input.backspace()
    #expect(input.marked == "このへんい")
    input.backspace()
    #expect(input.marked == "このへん")
    input.clear()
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
    input.editClause(.previous) { _, _ in ["市"] }
    input.apply(.roman)
    #expect(input.commit() == "si")
}

@Test func clauses() throws {
    var input = try composition()
    input.append("kyouhatenki")
    input.convert { _ in ["今日は天気"] }
    var context = ""
    let lookup = { (s: String, left: String) in
        context = left
        return ["きょう": ["今日", "京"], "きょうは": ["今日は"],
                                   "てんき": ["天気", "転記"]][s] ?? [s] }
    input.editClause(.shrink, using: lookup)
    #expect(input.reading == "きょう" && input.marked == "今日はてんき")
    input.select(1)
    input.editClause(.next, using: lookup)
    #expect(input.selections.map(\.text) == ["京"])
    #expect(context == "京")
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
    for (keys, expected) in ["konohennikuka": "このへんいくか", "konohennikuru": "このへんにくる",
                             "rennai": "れんあい", "konnichiha": "こんにちは", "ninniku": "にんにく",
                             "hannou": "はんのう", "sennendesu": "せんえんです", "konohennikuka?": "このへんいくか？"] {
        input.append(keys)
        let best = try #require(engine.resolve([input.reading] + input.alternativeReadings, context: ""))
        #expect(best.reading == expected)
        input.clear()
    }
    input.append("kinnen")
    input.resolve("きんえん")
    input.convert(alternatives: [("きんねん", ["近年"])]) { _ in ["禁煙"] }
    input.select(1)
    #expect(input.reading == "きんねん" && input.selections.first?.reading == "きんねん")
    input.select(0)
    #expect(input.reading == "きんえん")
    input.clear()
    input.append("konohennikuka")
    input.resolve("このへんいくか")
    input.preview("この辺行くか", revision: input.revision)
    input.append("?")
    #expect(input.marked == "この辺行くか？")
    #expect(input.commit() == "この辺行くか？")
    input.append("konohennikukaminnadeanna")
    let long = try #require(engine.resolve([input.reading] + input.alternativeReadings, context: ""))
    #expect(long.reading == "このへんいくかみんなであんな")
    input.resolve(long.reading)
    input.append(String(repeating: "tomodachito", count: 4) + "k")
    #expect(input.liveReading?.hasPrefix("このへんいくか") == true)
    input.backspace()
    #expect(input.reading.hasPrefix("このへんいくか"))
    input.clear()
    input.append("konohennika")
    input.resolve("このへんいか")
    input.append("ixgi")
    #expect(input.repair(engine: engine, preference: { _ in 0 })?.reading == "このへんいかいぎ")
    input.clear()
    for (left, reading, expected) in [("服を", "きる", "着る"), ("髪を", "きる", "切る"),
                                      ("田中", "まなぶ", "学"), ("山田", "まもる", "守")] {
        engine.resetLive()
        #expect(try engine.convert(reading, context: left, live: true, limit: 12).first == expected)
    }
    engine.resetLive()
    for (keys, expected) in ["denwawokkeru": "でんわをかける", "ashitanokaixgi": "あしたのかいぎ",
                             "tenkiwosgiraberu": "てんきをしらべる", "syrouiwoyomu": "しょるいをよむ",
                             "shinkasnen": "しんかんせん", "jidousah": "じどうしゃ",
                             "tosyokna": "としょかん", "kesgiomuwotukau": "けしごむをつかう"] {
        input.append(keys)
        let repair = input.repair(engine: engine, preference: { _ in 0 })
        #expect(repair?.reading == expected, "\(keys) → \(repair?.reading ?? "nil")")
        input.clear()
    }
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
    engine.setWords(["ぷろんぷと": "PROMPT"])
    #expect(try engine.convert("IMEつくるぷろんぷと", live: true).first == "IME作るPROMPT")
    engine.setWords(["ぷろんぷと": "PROMPT", "つくる": "作"])
    #expect(try engine.convert("IMEつくるぷろんぷと").first == "IME作PROMPT")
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
                             ("IMEtsukurupuronputo", "IME作るプロンプト"),
                             ("ＩＭＥtsukurupuronputo", "IME作るプロンプト"),
                             ("IMEtsukuripuronputo", "IME作りプロンプト"),
                             ("APImiru", "API見る"), ("AImanabu", "AI学ぶ"),
                             ("AIyomitu-ru", "AI読みツール"), ("IMEkaki", "IME書き"),
                             ("watashihaIMEtsukurupuronputo", "私はIME作るプロンプト"),
                             ("aiemui-tsukurupuronputo", "IME作るプロンプト"),
                             ("IMEuketsuke", "IME受付"), ("mousikomi", "申込"), ("mitumorisyo", "見積書"),
                             ("IMEaikotoba", "IME合言葉"), ("VIPmassyoumenn", "VIP真正面"),
                             ("PDFuchiawase", "PDF打合せ"), ("dai3maki", "第3巻"),
                             ("tsukurugamenn", "作る画面"), ("watashihatsukurugamenn", "私は作る画面"),
                             ("AIhanashi", "AI話"), ("tanakamanabu", "田中学"),
                             ("AImanabusann", "AI学さん"), ("2026iki", "2026生"),
                             ("IMEsakupuronputo", "IME作プロンプト"),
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
    input.append("kaAPI")
    for expected in ["かAP", "かA"] {
        input.backspace()
        #expect(input.marked == expected && input.reading == expected)
    }
    input.append("wo")
    #expect(input.commit() == "かAを")
    input.append("A")
    #expect(input.commit() == "あ")
    input.append("API")
    input.switchMode(ascii: true)
    input.backspace()
    input.backspace()
    #expect(input.commit() == "A")
    input.switchMode(ascii: false)
    input.append("kaka")
    input.switchMode(ascii: true)
    input.append("ka")
    input.backspace()
    #expect(input.marked == "かかk")
    input.backspace()
    input.backspace()
    #expect(input.marked == "か")
    input.clear()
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
    input.append("kyou")
    input.preview("今日", revision: input.revision)
    input.append("n")
    #expect(input.marked == "今日n")
    input.append("o")
    #expect(input.marked == "今日の")
    #expect(input.commit() == "今日の")
    input.append("niho")
    input.preview("仁保", revision: input.revision)
    input.append("n")
    #expect(input.marked == "仁保n")
    #expect(input.liveReading == nil)
    for (keys, expected) in [("n", "にほん"), ("'", "にほん"), ("de", "にほんで"), (".", "にほん。")] {
        var continued = input
        for key in keys { continued.append(String(key)) }
        #expect(continued.commit() == expected)
    }
    #expect(input.commit() == "にほん")
    input.append("123#API")
    #expect(input.liveReading == nil)
}

@Test func typoProtection() throws {
    let engine = try Mitsume(path: ".uso/models/nano")
    func repair(_ state: Composition) -> Composition.Repair? {
        state.repair(engine: engine, preference: { _ in 0 })
    }
    var input = try composition()
    input.append("hensyuusru")
    #expect(repair(input)?.reading == "へんしゅうする")
    input.preview("編集する", revision: input.revision, corrected: true)
    #expect(input.marked == "編集する")
    input.cancel()
    #expect(input.marked == "へんしゅうsる")
    #expect(repair(input)?.reading == nil)
    input.cancel()
    input.append("ohyaou")
    #expect(repair(input)?.reading == "おはよう")
    for (keys, expected) in ["konnichia": "こんにちは", "dedu": "です",
                             "arigtaougozaimasu": "ありがとうございます", "yorosihku": "よろしく",
                             "onegaisimsau": "おねがいします",
                             "kakuninsru": "かくにんする", "henaknsuru": "へんかんする",
                             "kyouhaiitenkideu": "きょうはいいてんきです",
                             "kudazai": "ください", "arigatougozaimashit": "ありがとうございました"] {
        var other = try composition()
        other.append(keys)
        let result = try #require(repair(other), "\(keys)")
        #expect(result.reading == expected)
        #expect((result.edit != nil) == (keys == "arigatougozaimashit"))
    }
    for keys in ["arigatouu", "github.com", "abc123", "sugoiii", "suru", "deru", "siru", "mazu", "matsu", "deau", "sueru", "hirune", "konnichiwa",
                 "arigatougozaimasu", "yorosiku", "konnnichiha", "GitHub", "shimasu", "sugoku", "suruwa",
                 "tottekuru", "hottokeeki", "gakkouniiku", "kittewokau", "matteimasu", "yattane", "shinkansen", "jidousha",
                 "konohennikuru", "kyouhaiitenki", "tabemasu", "tomodachi", "tosyokan", "koredesu"] {
        var other = try composition()
        other.append(keys)
        #expect(repair(other) == nil, "\(keys)")
    }
    input.switchMode(ascii: true)
    input.append("hensyuusru")
    #expect(repair(input)?.reading == nil)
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
    prefs.learn("きる", "着る", typo: false, context: "服を")
    prefs.learn("きる", "切る", typo: false, context: "髪を")
    for (context, expected) in ["服を": "着る", "髪を": "切る", "本を": "キル"] {
        #expect(prefs.rank(["キル"], for: "きる", context: context).first == expected)
    }
    #expect(!prefs.learned.keys.contains { $0.contains("服を") })
    prefs.fixed["きる"] = "斬る"
    #expect(prefs.rank([], for: "きる", context: "服を") == ["斬る"])
    prefs.reject("きる", "着る")
    #expect(prefs.learned.values.map(\.text) == ["切る"])
    for _ in 1...3 { prefs.learn("かいxぎ", "会議", typo: true, edit: "x→") }
    #expect(prefs.editBonus("x→") > 0 && prefs.automaticChoice("かいxぎ") == nil)
    var cleared = prefs
    cleared.learned["かいxぎ"] = nil
    #expect(cleared.editBonus("x→") == 0 && cleared.learned.count == 1)
    cleared.learned.removeAll()
    #expect(cleared.fixed == prefs.fixed && cleared.blocked == prefs.blocked)
    prefs.learning = false
    prefs.learn("きょう", "京", typo: false)
    #expect(prefs.learned.count == 2 && prefs.editBonus("x→") == 0)
    prefs.learned.removeAll()
    prefs.learning = true
    prefs.fixed["きょう"] = "京"
    prefs.blocked["きょう"] = ["教"]
    #expect(prefs.rank(["今日", "教"], for: "きょう") == ["京", "今日"])
    for i in 0..<256 {
        prefs.learn(String(UnicodeScalar(0x3041 + i / 16)!) + String(UnicodeScalar(0x3041 + i % 16)!), "語", typo: false)
    }
    prefs.learn("しんき", "新規", typo: false)
    #expect(prefs.learned.count == 256 && prefs.learned["しんき"]?.text == "新規")
    // The old format has neither an edit field nor a context suffix.
    let data = try PropertyListEncoder().encode(prefs)
    let copy = try PropertyListDecoder().decode(Preferences.self, from: data)
    #expect(copy == prefs)
    #expect(copy.rank([], for: "しんき") == ["新規"])
    #expect(copy.rank([], for: "しんき", context: "別の") == [])
}
