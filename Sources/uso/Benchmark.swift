import UsoCore
import Foundation

private let samples: [(group: String, reading: String, expected: String)] = [
    ("一般", "きょうはいいてんきですね", "今日はいい天気ですね"),
    ("一般", "きのうはあめだった", "昨日は雨だった"),
    ("一般", "あしたのよていをおしえて", "明日の予定を教えて"),
    ("一般", "でんしゃにのってかえる", "電車に乗って帰る"),
    ("一般", "ありがとうございます", "ありがとうございます"),
    ("一般", "はしをわたる", "橋を渡る"),
    ("長文", "あしたはあさからかいぎがあるのではやめにいえをでます", "明日は朝から会議があるので早めに家を出ます"),
    ("長文", "にほんごとえいごをきりかえながらぶんしょうをにゅうりょくする", "日本語と英語を切り替えながら文章を入力する"),
    ("技術", "あたらしいきのうをじっそうする", "新しい機能を実装する"),
    ("技術", "へんかんせいどをかいぜんする", "変換精度を改善する"),
    ("技術", "ぎっとはぶ", "GitHub"),
    ("技術", "たいぷすくりぷと", "TypeScript"),
    ("混在", "きょうはGitHubのIssueをかく", "今日はGitHubのIssueを書く"),
    ("混在", "Swiftでじっそうする", "Swiftで実装する"),
    ("混在", "こんにちはkonnichihaこんにちは", "こんにちはkonnichihaこんにちは"),
    ("混在", "APIをよびだす", "APIを呼び出す"),
    ("誤打", "こんにちあ", "こんにちは"),
    ("誤打", "ありがとうう", "ありがとう"),
    ("誤打", "きょうはいいてんきでう", "今日はいい天気です"),
    ("誤打", "へんかんそくどをあげり", "変換速度を上げる")
]

private func report(_ label: String, _ times: [Double]) {
    let sorted = times.sorted()
    let values = [50, 95, 99].map { p in
        String(format: "p%d %.2f", p, sorted[(sorted.count * p - 1) / 100])
    }
    print("\(label) n=\(times.count) " + values.joined(separator: " / ") + " ms")
}

func runBenchmark(_ engine: Mitsume) throws {
    let (_, first) = try measure { try engine.convert("にほんごにゅうりょく") }
    print(String(format: "first %.2f ms", first))
    var normal = [Double](), live = [Double](), final = [Double]()
    var top1 = 0, top5 = 0, liveHits = 0
    for round in 0..<5 {
        for sample in samples {
            let (result, time) = try measure { try engine.convert(sample.reading) }
            normal.append(time)
            if round == 0 {
                let rank = result.firstIndex(of: sample.expected).map { $0 + 1 }
                if rank == 1 { top1 += 1 }
                if rank != nil { top5 += 1 }
                print("[\(sample.group)] \(sample.reading) → \(result.first ?? "∅") (rank \(rank.map(String.init) ?? "-"))")
            }
        }
    }
    for sample in samples {
        engine.resetLive()
        var prefix = ""
        for character in sample.reading {
            prefix.append(character)
            let (result, time) = try measure { try engine.convert(prefix, live: true) }
            live.append(time)
            if prefix == sample.reading {
                final.append(time)
                if result.first == sample.expected { liveHits += 1 }
                else { print("[live] \(prefix) → \(result.first ?? "∅")") }
            }
        }
    }
    print("top1 \(top1)/\(samples.count), top5 \(top5)/\(samples.count), live top1 \(liveHits)/\(samples.count)")
    report("normal", normal)
    report("live", live)
    report("live last", final)
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    if status == KERN_SUCCESS {
        print(String(format: "end RSS %.1f MiB", Double(info.resident_size) / 1048576))
    }
    var usage = rusage()
    if getrusage(RUSAGE_SELF, &usage) == 0 {
        print(String(format: "peak RSS %.1f MiB", Double(usage.ru_maxrss) / 1048576))
    }
}

func measure<T>(_ action: () throws -> T) rethrows -> (T, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try action()
    return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
}
