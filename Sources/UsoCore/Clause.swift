import Foundation

extension String {
    // Foundation's transform turns ー into a vowel (コーヒー → こおひい).
    package var hiragana: String {
        String(String.UnicodeScalarView(unicodeScalars.map { scalar in
            ("ァ"..."ヶ").contains(scalar) || ("ヽ"..."ヾ").contains(scalar)
                ? Unicode.Scalar(scalar.value - 0x60)! : scalar
        }))
    }
}

struct Clause {
    var reading: String
    var text: String
    var selected = false

    static func tokens(_ text: String) -> [Clause] {
        let source = text as NSString
        guard let tokenizer = CFStringTokenizerCreate(nil, text as CFString, CFRangeMake(0, source.length),
                                                       kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
        else { return [] }
        var result = [Clause]()
        var offset = 0
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            if offset < range.location {
                let gap = source.substring(with: NSRange(location: offset, length: range.location - offset))
                result.append(Clause(reading: gap, text: gap))
            }
            let word = source.substring(with: NSRange(location: range.location, length: range.length))
            var reading = word.hiragana
            if word.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
               let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
               let kana = latin.applyingTransform(.latinToHiragana, reverse: false), !kana.isEmpty {
                reading = kana
            }
            result.append(Clause(reading: reading, text: word))
            offset = range.location + range.length
        }
        if offset < source.length {
            let tail = source.substring(from: offset)
            result.append(Clause(reading: tail, text: tail))
        }
        return result
    }

    static func split(_ text: String, reading: String) -> [Clause] {
        let words = tokens(text)
        // Never replace a user's reading with a guessed pronunciation.
        guard words.map(\.reading).joined() == reading else { return [Clause(reading: reading, text: text)] }
        let suffixes: Set<String> = ["は", "が", "を", "に", "と", "で", "の", "も", "へ", "から", "まで",
                                     "です", "ます", "た", "て", "ね", "よ", "。", "、"]
        var clauses = [Clause]()
        for word in words {
            if !clauses.isEmpty, suffixes.contains(word.text) {
                clauses[clauses.count - 1].reading += word.reading
                clauses[clauses.count - 1].text += word.text
            } else {
                clauses.append(word)
            }
        }
        return clauses
    }
}

extension Composition {
    package static func reading(for text: String) -> String {
        Clause.tokens(text).map(\.reading).joined()
    }

    package static func wordRange(in text: String, caret: Int) -> NSRange? {
        var start = 0
        var previous: NSRange?
        for word in Clause.tokens(text) {
            let range = NSRange(location: start, length: word.text.utf16.count)
            start = NSMaxRange(range)
            guard word.text.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil else { continue }
            if NSLocationInRange(caret, range) { return range }
            if start == caret { previous = range }
        }
        return previous
    }
}
