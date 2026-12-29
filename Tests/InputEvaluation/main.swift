import InputMethodKit
import UsoCore

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

// The converter queue writes these timestamps. Read only after joining the request.
final class Trace: @unchecked Sendable {
    var times = [String: Double]()
    var onLive: (@Sendable () -> Void)?
    func begin(_ name: String, _ queued: Double) {
        times[name + ".queue", default: 0] += now() - queued
        times[name + ".start"] = now()
        if name == "live" { onLive?() }
    }
    func end(_ name: String) {
        times[name + ".end"] = now()
        times[name + ".work", default: 0] += now() - times[name + ".start"]!
    }
}
let trace = Trace()
var beforeRefinement: (@MainActor () -> Void)?
nonisolated(unsafe) var secure = false
func IsSecureEventInputEnabled() -> Bool { secure }

@MainActor final class Client: NSObject {
    let view: NSTextView
    init(view: NSTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))) {
        self.view = view
    }
    var hideContext = false
    var mode = ""
    var changes = 0
    var updated = 0.0
    @objc func selectedRange() -> NSRange { view.selectedRange() }
    @objc func attributedSubstringFromRange(_ range: NSRange) -> NSAttributedString? {
        if hideContext && range.location == 0 { return nil }
        return view.attributedSubstring(forProposedRange: range, actualRange: nil)
    }
    @objc func attributesForCharacterIndex(_ index: Int, lineHeightRectangle rect: UnsafeMutablePointer<NSRect>) -> NSDictionary {
        let frame = NSScreen.main!.visibleFrame
        rect.pointee = NSRect(x: frame.maxX - 2, y: frame.minY + 2, width: 1, height: 18)
        return [:]
    }
    @objc func windowLevel() -> Int { 0 }
    @objc func selectMode(_ value: String) { mode = value }
    @objc func selectInputMode(_ value: String) { mode = value }
    @objc func setMarkedText(_ text: NSAttributedString, selectionRange: NSRange, replacementRange: NSRange) {
        let before = view.string
        view.setMarkedText(text, selectedRange: selectionRange, replacementRange: replacementRange)
        if view.string != before { changes += 1 }
        updated = now()
    }
    @objc func insertText(_ text: Any, replacementRange: NSRange) {
        view.insertText(text, replacementRange: replacementRange)
    }
}
class_addProtocol(Client.self, IMKTextInput.self)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let base = URL(fileURLWithPath: ".build/Uso.app/Contents/Resources")
let romaji = try Romaji(url: base.appendingPathComponent("romaji.tsv"))
let start = now()
let mediumPath = URL(fileURLWithPath: ".uso/models/medium").path
#if BASELINE
let converter = Converter(path: base.appendingPathComponent("nano").path)
let medium: Converter? = nil
#else
let converter = Converter(path: CommandLine.arguments.contains("--medium") ? mediumPath : base.appendingPathComponent("nano").path, tables: base)
let medium = CommandLine.arguments.contains("--hybrid") ? Converter(path: mediumPath, tables: base) : nil
precondition(converter.loaded && medium?.loaded != false)
#endif
print("init ms", now() - start)
let candidatePanel = CandidatePanel()
let client = Client()
let controller = InputController(server: nil, delegate: nil, client: nil)!
precondition(Bundle.main.bundleIdentifier == nil)
if CommandLine.arguments.contains("--read-settings") {
    let prefs = Preferences.load()
    precondition(prefs.learning && prefs.automatic && prefs.rank(["今日"], for: "きょう") == ["京"])
    precondition(prefs.learned.isEmpty)
    typeKeys("kyou")
    key(49, " ")
    precondition(controller.choices.first == "京" && !controller.choices.contains("今日"))
    key(36)
    exit(0)
}
Preferences().save()

@MainActor func key(_ code: UInt16, _ text: String = "", _ flags: NSEvent.ModifierFlags = [], target: Client = client) {
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: now()/1000,
                                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                isARepeat: false, keyCode: code)!
    precondition(controller.handle(event, client: target) == !secure)
}

// | switches to literal input, / returns to kana, < deletes one input character.
let samples = [
    ("short","kyou","今日"), ("short","henkann","変換"),
    ("long","kyouhaiitenkinanodekouenwosanposhimasu","今日はいい天気なので公園を散歩します"),
    ("long","ashitanokaigideshiryouwohaifushimasu","明日の会議で資料を配布します"),
    ("tech","gittohabu","GitHub"), ("tech","ko-dekkusuderebyu-suru","Codexでレビューする"),
    ("mixed","APIwojissousuru","APIを実装する"), ("mixed","6madezenbujissoushite","6まで全部実装して"),
    ("mixed","kyou|GitHub/wotukau","きょうGitHubを使う"), ("delete","henkannka<","変換"),
    ("typo","hensyuusru","編集する"), ("typo","arigtaougozaimasu","ありがとうございます"),
    ("typo","denwawokkeru","電話をかける"), ("typo","ashitanokaixgi","明日の会議"),
    ("typo","tenkiwosgiraberu","天気を調べる"), ("typo","syrouiwoyomu","書類を読む"),
    ("protect","denwawokakeru","電話をかける"), ("protect","ashitanokaigi","明日の会議"),
    ("protect","tenkiwoshiraberu","天気を調べる"), ("protect","syoruiwoyomu","書類を読む"),
    ("protect","sugoiii","すごいいい"), ("protect","tanaka","田中"),
    ("context","fukuwo:kiru","着る"), ("context","kamiwo:kiru","切る"),
    ("context","honwo:kiru","切る"), ("context","kawa:hashi","橋"),
    ("protect","nihon","日本"), ("protect","kyou|konnichia/tenki","きょうkonnichia天気")
]
func summarize(_ data: [String: [Double]]) {
    for name in data.keys.sorted() {
        let values = data[name]!.sorted()
        func p(_ n: Double) -> Double { values[Int(ceil(Double(values.count) * n)) - 1] }
        print(name, values.count, String(format: "%.2f %.2f max %.2f", p(0.5), p(0.95), values.last!))
    }
}
@MainActor func prepare(_ keys: String) -> String {
    let parts = keys.split(separator: ":")
    client.view.string = ""
    if parts.count == 2 {
        for c in parts[0] { key(0, String(c)) }
        key(49, " ")
        let surface = ["kamiwo": "髪を", "fukuwo": "服を", "honwo": "本を", "kawa": "かわ"][String(parts[0])]!
        if client.view.string == surface { key(36) }
        else { controller.chooseCandidate(controller.choices.firstIndex(of: surface)!) }
    }
    return String(parts.last!)
}

@MainActor func typeKeys(_ keys: String) {
    for c in keys { key(0, String(c)) }
}

#if !BASELINE
@MainActor func compatibility() async {
    client.view.string = ""
    if medium == nil {
        var settings = Preferences()
        for (enabled, wait) in [(true, false), (false, true), (true, true)] {
            settings.contextSuggestions = enabled
            settings.save()
            typeKeys("wakajinishitatame,atowotsuida")
            if wait { await controller.previewTask?.value }
            let preview = client.view.string
            key(49, " ")
            await controller.previewTask?.value
            precondition(!wait || controller.choices.first == preview)
            precondition((controller.choices[1] == "若死にしたため、跡を継いだ") == (enabled && wait))
            key(36)
            client.view.string = ""
        }
        Preferences().save()
    }
    typeKeys("kaka")
    key(51)
    precondition(client.view.string == "か")
    key(4, "", .control)
    precondition(client.view.string.isEmpty && !client.view.hasMarkedText())
    // Space while a multi-reading comparison is still in flight must join it.
    trace.times = [:]
    typeKeys("kinnennnosennenn")
    await withCheckedContinuation { ready in trace.onLive = { ready.resume() } }
    key(49, " ")
    trace.onLive = nil
    precondition(trace.times["comparisons"] == 1)
    key(36)
    client.view.string = ""
    for preview in [false, true] {
        typeKeys("konohennikuka")
        if preview {
            await controller.previewTask?.value
            precondition(client.view.string == "この辺行くか")
        }
        key(49, " ")
        precondition(controller.choices.first == "この辺行くか")
        key(36)
        client.view.string = ""
    }
    for (keys, original, alternate) in [("kinnenn", "近年", "禁煙"), ("sennen", "千年", "千円"),
                                        ("kinnen", "近年", "禁煙"), ("kannen", "観念", "肝炎"),
                                        ("kennin", "兼任", "牽引"), ("tennin", "転任", "店員"),
                                        ("kenninsuru", "兼任する", "牽引する"), ("zennin", "善人", "全員")] {
        trace.times = [:]
        typeKeys(keys)
        await controller.previewTask?.value
        if keys == "sennen" { precondition(client.view.string == "せんねn") }
        key(49, " ")
        if keys == "sennen" { precondition(trace.times["comparisons"] == 1) }
        precondition(controller.choices.prefix(8).contains(original) && controller.choices.contains(alternate), keys)
        controller.chooseCandidate(controller.choices.firstIndex(of: original)!)
        precondition(client.view.string == original)
        client.view.string = ""
    }
    typeKeys("konohennikuka")
    await controller.previewTask?.value
    typeKeys("mo")
    key(36)
    precondition(client.view.string == "この辺行くかも")
    client.view.string = ""
    typeKeys("konohennikuka")
    await controller.previewTask?.value
    typeKeys("?")
    key(36)
    precondition(client.view.string == "この辺行くか？")
    client.view.string = ""
    typeKeys("konohennikuka")
    await controller.previewTask?.value
    typeKeys("d")
    await controller.previewTask?.value
    precondition(client.view.string == "この辺行くかd")
    typeKeys("ouka,tomodachitotomodachitotomodachitotomodachitotomodachito")
    await controller.previewTask?.value
    key(49, " ")
    precondition(controller.choices.first?.hasPrefix("この辺行くか") == true)
    key(36)
    client.view.string = ""
    typeKeys("kyouhawtenkigaii")
    await controller.previewTask?.value
    precondition(client.view.string == "今日はw天気がいい")
    key(36)
    client.view.string = ""
    typeKeys("konnichiha")
    key(102)
    typeKeys("konnichiha")
    key(104)
    typeKeys("konnichiha")
    let mixed = "こんにちはkonnichihaこんにちは"
    precondition(client.view.string == mixed && client.view.markedRange().length == mixed.utf16.count)
    key(36)
    precondition(client.mode.hasSuffix(".Japanese") && !client.view.hasMarkedText() && client.view.string == mixed)
    client.view.string = ""
    typeKeys("henkann")
    key(49, " ")
    precondition(NSScreen.main!.visibleFrame.contains(candidatePanel.frame))
    key(49, " ")
    candidatePanel.click(1)
    precondition(client.view.string == "返還" && !client.view.hasMarkedText())
    key(15, "r", [.control, .shift])
    key(53)
    precondition(client.view.string == "返還" && !client.view.hasMarkedText())
    typeKeys("kyouhatenki")
    key(49, " ")
    key(123)
    let length = controller.focusLength
    key(124, "", .shift)
    precondition(controller.focusLength > length)
    key(123, "", .shift)
    precondition(controller.focusLength == length)
    key(36)
    let other = Client()
    for deactivate in [false, true] {
        other.view.string = ""
        do {
            let proxy = Client(view: other.view)
            for c in "nihon" { key(0, String(c), target: proxy) }
        }
        let callback = Client(view: other.view)
        if deactivate { controller.deactivateServer(callback) }
        else { controller.commitComposition(callback) }
        precondition(other.view.string == "にほん" && !other.view.hasMarkedText())
    }
    other.view.string = ""
    client.view.string = ""
    typeKeys("nihon")
    key(0, "a", target: other)
    controller.commitComposition(client)
    precondition(client.view.string == "にほん" && !client.view.hasMarkedText() && other.view.string == "あ")
    key(36, target: other)
    var learning = Preferences()
    learning.learning = true
    learning.save()
    client.view.string = ""
    for hidden in [true, false] {
        client.view.string = "服を切る"
        client.view.setSelectedRange(NSRange(location: 2, length: 2))
        client.hideContext = hidden
        key(15, "r", [.control, .shift])
        controller.chooseCandidate(controller.choices.firstIndex(of: "着る")!)
        let history = Preferences.load()
        precondition(history.learned["きる"] == nil && history.learned.isEmpty == hidden)
        if !hidden { precondition(history.rank([], for: "きる", context: "服を") == ["着る"]) }
    }
    learning.save()
    client.view.string = ""
    typeKeys("tennin")
    key(49, " ")
    controller.chooseCandidate(controller.choices.firstIndex(of: "転任")!)
    precondition(Preferences.load().learned["てんにん"]?.text == "転任")
    client.view.string = ""
    typeKeys("tennin")
    key(49, " ")
    precondition(controller.choices.first == "転任")
    key(36)
    learning.save()
    for cancel in [false, true] {
        client.view.string = ""
        typeKeys("kyou")
        key(49, " ")
        if cancel { key(49, " "); key(53) }
        key(36)
        precondition(Preferences.load().learned.isEmpty)
    }
    client.view.string = ""
    typeKeys("kyou")
    key(49, " ")
    key(49, " ")
    let prior = Preferences.load()
    secure = true
    key(0, "x", target: other)
    secure = false
    controller.commitComposition(other)
    precondition(other.view.string == "あ" && Preferences.load() == prior && controller.choices.isEmpty)
    client.view.unmarkText()
    for code: UInt16 in [53, 6] {
        var prefs = Preferences()
        prefs.learning = true
        prefs.automatic = true
        prefs.save()
        for _ in 0..<3 {
            client.view.string = ""
            typeKeys("hensyuusru")
            key(49, " ")
            controller.chooseCandidate(1)
        }
        client.view.string = ""
        typeKeys("hensyuusru")
        await controller.previewTask?.value
        precondition(controller.correctionShown && client.view.string == "編集する")
        key(code, "", code == 6 ? .control : [])
        precondition(client.view.string == "へんしゅうsる" && Preferences.load().blocked["へんしゅうsる"] == ["編集する"])
        key(53)
    }
    var saved = Preferences.load()
    saved.fixed["きょう"] = "京"
    saved.blocked["きょう"] = ["今日"]
    saved.learned.removeAll()
    saved.save()
    UserDefaults.standard.synchronize()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--read-settings"]
    try! child.run()
    child.waitUntilExit()
    precondition(child.terminationStatus == 0)
    Preferences().save()
    print("compatibility passed")
}

@MainActor func checkRefinement() async {
    for action in 0..<4 {
        client.view.string = ""
        typeKeys(samples[2].1)
        var expected: String?
        var updated = 0.0
        beforeRefinement = {
            switch action {
            case 0: key(0, "a")
            case 1: key(49, " "); key(49, " ")
            case 2: key(102); key(0, "x")
            default: key(36)
            }
            expected = client.view.string
            updated = client.updated
        }
        await controller.previewTask?.value
        beforeRefinement = nil
        precondition(expected == client.view.string && updated == client.updated)
        if action != 3 { key(36) }
        if action == 2 { key(104) }
    }
    print("late Medium results discarded")
}

#endif

Task { @MainActor in
    #if !BASELINE
    if CommandLine.arguments.contains("--delays") {
        for delay in [45, 120, 200] {
            var settings = Preferences()
            settings.delay = delay
            settings.contextSuggestions = false
            settings.save()
            var during = 0, stops = [Double](), correct = 0, total = 0
            for (_, text, expected) in [samples[0], samples[2], samples[3], ("nn","konohennikuka","この辺行くか")] {
                client.view.string = ""
                for (i, c) in text.enumerated() {
                    let start = now()
                    key(0, String(c))
                    let before = client.changes
                    if i + 1 < text.count {
                        try? await Task.sleep(for: .milliseconds(100))
                        during += client.changes - before
                    } else {
                        await controller.previewTask?.value
                        stops.append(now() - start)
                        if client.view.string == expected { correct += 1 }
                    }
                    total += 1
                }
                key(36)
            }
            print(delay, total, during, stops, correct)
        }
        Preferences().save()
        exit(0)
    }
    if CommandLine.arguments.contains("--kana") {
        while let line = readLine() {
            let fields = line.components(separatedBy: "\t")
            converter.reset()
            var words = converter.candidates(fields[1], context: fields[0])
            if CommandLine.arguments.contains("--context") {
                let suggestion = await Nagamochi.suggest(fields[1], context: fields[0])
                Nagamochi.promote(suggestion, in: &words)
            }
            print(String(decoding: try! JSONEncoder().encode(Array(words.prefix(32))), as: UTF8.self))
        }
        exit(0)
    }
    if CommandLine.arguments.contains("--compare") {
        let extra = [
            ("nn","konohennikuka","この辺行くか"), ("nn","konohennikuru","この辺に来る"),
            ("nn","konohennikukaminnadeanna","この辺行くかみんなであんな"),
            ("nn","kinnen","近年"), ("nn","kannen","観念"), ("nn","kennin","兼任"),
            ("nn","tennin","転任"), ("nn","kenninsuru","兼任する"), ("nn","zennin","善人"),
            ("nn","konnichiha","こんにちは"), ("nn","ninniku","ニンニク"), ("nn","rennai","恋愛"),
            ("phrase","kinnennohoudou","近年の報道"), ("phrase","kinnenseki","禁煙席"),
            ("phrase","kenninnosensei","兼任の先生"), ("phrase","kurumawokenninsuru","車を牽引する"),
            ("phrase","tenningasukunai","店員が少ない"), ("phrase","shitenhetenninsuru","支店へ転任する")
        ]
        for (kind, keys, expected) in samples + extra where !keys.contains("|") && !keys.contains("<") {
            let input = prepare(keys)
            let context = client.view.string
            typeKeys(input)
            await controller.previewTask?.value
            let begin = now()
            key(49, " ")
            let elapsed = now() - begin
            let row: [String: Any] = ["kind": kind, "keys": input, "context": context, "expected": expected,
                                      "reading": controller.evaluationReading, "uso": Array(controller.choices.prefix(32)), "space": elapsed]
            print(String(decoding: try! JSONSerialization.data(withJSONObject: row), as: UTF8.self))
            key(36)
        }
        exit(0)
    }
    if CommandLine.arguments.contains("--check") {
        if medium != nil { await checkRefinement() }
        await compatibility()
        exit(0)
    }
    if CommandLine.arguments.contains("--learn") {
        var prefs = Preferences()
        prefs.learning = true
        prefs.automatic = true
        prefs.save()
        for (kind, keys, expected) in samples where kind == "typo" || ["kamiwo:kiru", "fukuwo:kiru"].contains(keys) {
            for _ in 0..<3 {
                typeKeys(prepare(keys))
                key(49, " ")
                controller.chooseCandidate(controller.choices.firstIndex(of: expected)!)
            }
        }
    }
    #endif
    var data = [String: [Double]]()
    let paced = CommandLine.arguments.contains("--paced")
    let cases = paced ? [samples[0], samples[1], samples[2], samples[3],
                        ("nn", "kinnenn", "近年"), ("nn", "sennen", "千年"),
                        ("nn", "konohennikuka", "この辺行くか"), ("nn", "kinnennnosennen", "近年の千年")] : samples
    for round in 0...3 {
        var first = 0, five = 0, fixed = 0, wrong = 0, rewrites = 0, liveHits = 0, extra = 0
        for (kind, keys, expected) in cases {
            let input = prepare(keys)
            let prior = client.view.string
            trace.times = [:]
            var last = 0.0
            for (i, c) in input.enumerated() {
                if paced && i > 0 { try? await Task.sleep(for: .milliseconds(100)) }
                last = now()
                switch c {
                case "|": key(102)
                case "/": key(104)
                case "<": key(51)
                default: key(0, String(c))
                }
                data["key", default: []].append(client.updated - last)
            }
            let initial = client.changes
            await controller.previewTask?.value
            let live = client.view.string
            if live == prior + expected { liveHits += 1 }
            rewrites += client.changes - initial
            extra += max(0, client.changes - initial - 1)
            data["complete", default: []].append(now() - last)
            if kind == "protect" && controller.correctionShown { wrong += 1 }
            data["stable", default: []].append(client.updated - last)
            data[kind + ".stable", default: []].append(client.updated - last)
            if let update = trace.times["live.update"] { data["live.update", default: []].append(update) }
            if let end = trace.times["live.end"], end >= last, end <= client.updated { data["live.delivery", default: []].append(client.updated - end) }
            let space = now()
            key(49, " ")
            let shown = now()
            data["space", default: []].append(shown - space)
            if let render = trace.times["space.render"] { data["space.ui", default: []].append(shown - render) }
            data[kind == "nn" ? "ambiguous" : "ordinary", default: []].append(shown - space)
            data[kind + ".space", default: []].append(shown - space)
            for (name, value) in trace.times where name.hasSuffix(".queue") || name.hasSuffix(".work") {
                data[name, default: []].append(value)
            }
            let words = controller.choices
            let prefix = kind == "context" ? "" : String(client.view.string.dropLast(words[0].count))
            let hit = words.firstIndex { prefix + $0 == expected }
            if hit == 0 { first += 1 }
            if (hit ?? 99) < 5 {
                five += 1
                if kind == "typo" { fixed += 1 }
            }
            if round == 0 { print(keys, live, words.prefix(2), hit ?? -1, live == prior + expected) }
            key(36)
            if round == 0 && keys == samples[0].1 { print("cold"); summarize(data); data = [:] }
        }
        print("round", round, "top1/5 typo5 wrong rewrites live extra", first, five, fixed, wrong, rewrites, liveHits, extra)
        if round == 0 { data = [:] }
    }
    summarize(data)
    #if !BASELINE
    var race = [String: [Double]]()
    for _ in 0..<(!paced && medium == nil && !CommandLine.arguments.contains("--medium") ? 10 : 0) {
        client.view.string = ""
        trace.times = [:]
        for (i, c) in samples[2].1.enumerated() {
            key(0, String(c))
            if i + 1 < samples[2].1.count { try? await Task.sleep(for: .milliseconds(8)) }
        }
        await withCheckedContinuation { ready in trace.onLive = { ready.resume() } }
        let start = now()
        key(49, " ")
        let shown = now()
        trace.onLive = nil
        race["race.total", default: []].append(shown - start)
        race["race.queue", default: []].append(trace.times["space.queue"]!)
        race["race.work", default: []].append(trace.times["space.work"]!)
        race["race.ui", default: []].append(shown - trace.times["space.render"]!)
        let second = controller.choices[1]
        key(49, " ")
        key(36)
        await controller.previewTask?.value
        precondition(client.view.string == second && !client.view.hasMarkedText())
    }
    summarize(race)
    #endif
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print("peak MiB", usage.ru_maxrss / 1048576)
    exit(0)
}
app.run()
