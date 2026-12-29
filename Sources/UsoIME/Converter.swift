import Foundation
import UsoCore

// Only the serial queue touches the native runtime. The UI owns the request task.
final class Converter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Uso.Nano", qos: .userInitiated)
    private let engine: Mitsume?
    private let lexicon: ExactLexicon?
    private let kanji: [String: String]
    private let signs: [String: String]
    private let terms: [String: String]
    private let liveTerms: [String: String]
    private let lock = NSLock()
    private var request = 0
    private var fullResult: (reading: String, context: String, words: [String])?
    private var resolved: (context: String, results: [Mitsume.Result])?
    private var nativeWords: [String: String] = [:]

    #if EVALUATION
    var loaded: Bool { engine != nil }
    #endif

    init(path: String, tables: URL? = nil) {
        let resources = tables ?? URL(fileURLWithPath: path).deletingLastPathComponent()
        func table(_ name: String) -> [String: String] {
            guard let data = try? String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8) else {
                NSLog("Uso: missing %@", name)
                return [:]
            }
            var result = [String: String]()
            for line in data.split(separator: "\n") {
                let pair = line.split(separator: "\t", maxSplits: 1)
                if pair.count == 2 { result[String(pair[0])] = String(pair[1]) }
            }
            return result
        }
        kanji = table("single_kanji.tsv")
        signs = table("signs.tsv")
        let entries = table("terms.tsv")
        terms = entries.mapValues { String($0.prefix { $0 != "\t" }) }
        liveTerms = terms.filter { entries[$0.key]?.hasSuffix("\tlive") == true }
        engine = try? Mitsume(path: path)
        lexicon = engine == nil ? try? ExactLexicon(url: URL(fileURLWithPath: path).appendingPathComponent("lexicon.dict")) : nil
        if engine == nil { NSLog("Uso: Nano unavailable, using dictionary fallback") }
    }

    func setWords(_ words: [String: String]) {
        queue.async { [self] in
            guard nativeWords != words, let engine, engine.setWords(words) >= 0 else { return }
            nativeWords = words
            fullResult = nil
            resolved = nil
        }
    }

    func begin(_ reading: String, text: String, context: String, keys: String?) -> Mitsume.Edit? {
        queue.sync { engine?.begin(reading, text: text, context: context, keys: keys) }
    }

    func edit(_ session: Mitsume.Edit, selected: String, action: Composition.ClauseEdit) -> Mitsume.Snapshot? {
        queue.sync {
            guard let engine, var result = engine.edit(session, selected: selected, action: action),
                  let reading = result.focusedReading else { return nil }
            result.words = combined(reading, words: result.words, exact: engine.lookup(reading), typed: [])
            return result
        }
    }

    // Only promote unambiguous terms at the start of a reading, never arbitrary substrings.
    private func predictions(_ reading: String, context: String, live: Bool, limit: UInt32, resolved: Bool = false) -> [String] {
        var prefix = ""
        var remaining = reading
        if let term = liveTerms[reading] {
            prefix = term
        } else if let match = liveTerms.keys.filter({ key in
            guard reading.hasPrefix(key), let next = reading.dropFirst(key.count).first else { return false }
            return "はがをにでとのもへ、。".contains(next)
        }).max(by: { $0.count < $1.count }) {
            prefix = liveTerms[match] ?? ""
            remaining = String(reading.dropFirst(match.count))
        }
        let split = remaining != reading
        let left = split ? context + prefix : context
        // If Mitsume has promoted a prefix, the live result only ranks the tail.
        // Check both sides of conversion to cover promotion and rollback.
        var words: [String]
        if !live || resolved, let fullResult, fullResult.reading == remaining, fullResult.context == left {
            words = Array(fullResult.words.prefix(Int(limit)))
        } else {
            let reusable = live && engine?.hasLivePrefix == false
            words = (try? engine?.convert(remaining, context: left, live: live, limit: reusable ? 32 : limit)) ?? []
            if live {
                fullResult = reusable && engine?.hasLivePrefix == false && !words.isEmpty ? (remaining, left, words) : nil
                words = Array(words.prefix(Int(limit)))
            }
        }
        if live, remaining.contains(where: \.isASCII) {
            let literal = remaining.filter(\.isASCII)
            // A kana span may legitimately produce ASCII (e.g. APIをぎっとはぶ → APIをGitHub).
            let surfaces = [liveTerms, nativeWords].flatMap { table in
                table.compactMap { key, value -> String? in
                    guard value.contains(where: \.isASCII), !key.contains(where: \.isASCII),
                          remaining.contains(key) else { return nil }
                    return value
                }
            }.sorted { $0.count > $1.count }
            words.removeAll { word in
                if word.filter(\.isASCII) == literal { return false }
                var rest = word
                for surface in surfaces {
                    guard let range = rest.range(of: surface) else { continue }
                    rest.removeSubrange(range)
                    if rest.filter(\.isASCII) == literal { return false }
                }
                return true
            }
        }
        if split {
            let promoted = words.map { prefix + $0 }
            if live { return promoted }
            // Space must also offer interpretations without the suggested term.
            let alternatives = (try? engine?.convert(reading, context: context, limit: limit)) ?? []
            return promoted.prefix(2) + alternatives + promoted.dropFirst(2)
        }
        if prefix.isEmpty { return words }
        return [prefix] + words.filter { $0 != prefix }
    }

    private func resolveReading(_ reading: String, alternatives: [String], context: String,
                                preferences: Preferences) -> String {
        guard !alternatives.isEmpty, let engine else { return reading }
        let readings = [reading] + alternatives
        if resolved?.context != context || Set(resolved?.results.map(\.reading) ?? []) != Set(readings) {
            #if EVALUATION
            trace.times["comparisons", default: 0] += 1
            #endif
            // Keep a dictionary word on a close call. Phrases still compete on model score.
            let margin: Float = engine.wordCost(reading) == nil ? 0 : 2
            resolved = (context, engine.rankedReadings(readings, context: context, margin: margin))
        }
        guard let results = resolved?.results, let first = results.first else { return reading }
        let preferred = readings.first { !preferences.rank([], for: $0, context: context).isEmpty }
        let best = results.first { $0.reading == preferred } ?? first
        fullResult = (best.reading, context, best.words)
        return best.reading
    }

    func resolve(_ reading: String, alternatives: [String], context: String,
                 preferences: Preferences) -> (reading: String, others: [(String, [String])]) {
        queue.sync {
            let chosen = resolveReading(reading, alternatives: alternatives, context: context, preferences: preferences)
            let others = ([reading] + alternatives).filter { $0 != chosen }.map { other in
                let words = resolved?.results.first { $0.reading == other }?.words ?? []
                let exact = engine?.lookup(other) ?? lexicon?.lookup(other) ?? []
                return (other, preferences.rank(words + exact + [other], for: other, context: context))
            }
            return (chosen, others)
        }
    }

    func repair(_ state: Composition, context: String, preferences: Preferences) -> Composition.Repair? {
        queue.sync {
            guard let engine else { return nil }
            return state.repair(engine: engine, context: context, preference: preferences.editBonus)
        }
    }

    func learnedRepair(_ state: Composition, context: String, preferences: Preferences) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let repair = engine.flatMap { state.repair(engine: $0, context: context, preference: preferences.editBonus) }
                continuation.resume(returning: repair?.edit == nil ? repair?.reading : nil)
            }
        }
    }

    func candidates(_ reading: String, context: String = "", keys: String? = nil) -> [String] {
        #if EVALUATION
        let start = now()
        #endif
        return queue.sync {
            #if EVALUATION
            trace.begin("space", start)
            defer { trace.end("space") }
            #endif
            let words = predictions(reading, context: context, live: false, limit: 32)
            let exact = engine?.lookup(reading) ?? lexicon?.lookup(reading) ?? []
            let typed = keys.flatMap { engine?.typed($0, reading: reading, context: context) } ?? []
            return combined(reading, words: words, exact: exact, typed: typed)
        }
    }

    private func combined(_ reading: String, words: [String], exact: [String], typed: [String]) -> [String] {
        var result = Array(words.prefix(5))
        if let term = terms[reading], !result.contains(term) {
            result.insert(term, at: min(1, result.count))
        }
        var symbols = [String]()
        var searched = Set<String>()
        for key in [reading] + words + exact where searched.insert(key).inserted {
            if let matches = signs[key] { symbols += matches.split(separator: " ").map(String.init) }
        }
        let characters = (kanji[reading] ?? "").filter { !("ぁ"..."ゖ").contains($0) }.map(String.init)
        if reading.contains(where: { $0.isASCII }), let english = typed.first, !result.contains(english) {
            result.insert(english, at: min(1, result.count))
        }
        result += typed.prefix(3)
        result += exact.prefix(8)
        result += symbols.prefix(6)
        result += characters.prefix(12)
        result += words.dropFirst(5)
        result += typed.dropFirst(3)
        result += exact.dropFirst(8)
        result += characters.dropFirst(12)
        result += symbols.dropFirst(6)
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    func live(_ reading: String, context: String, alternatives: [String] = [], preferences: Preferences = Preferences()) async -> (reading: String, words: [String]) {
        let ticket = lock.withLock {
            request += 1
            return request
        }
        #if EVALUATION
        let start = now()
        #endif
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard lock.withLock({ request == ticket }) else {
                    continuation.resume(returning: (reading, []))
                    return
                }
                #if EVALUATION
                trace.begin("live", start)
                #endif
                let chosen = resolveReading(reading, alternatives: alternatives, context: context, preferences: preferences)
                let result = predictions(chosen, context: context, live: true, limit: 12, resolved: !alternatives.isEmpty)
                #if EVALUATION
                trace.end("live")
                #endif
                continuation.resume(returning: (chosen, result))
            }
        }
    }

    func reset() {
        lock.withLock { request += 1 }
        queue.async { [self] in
            engine?.resetLive()
            fullResult = nil
            resolved = nil
        }
    }
}
