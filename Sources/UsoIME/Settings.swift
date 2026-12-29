import SwiftUI
import UsoCore

@MainActor
enum Settings {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let panel = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            panel.title = "Uso 設定"
            panel.styleMask = [.titled, .closable]
            panel.isReleasedWhenClosed = false
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @AppStorage("halfKatakana") private var halfKatakana = false
    @State private var prefs = Preferences.load()
    @State private var reading = ""
    @State private var word = ""
    @State private var confirmClear = false

    private func change(_ update: (inout Preferences) -> Void) {
        // The IME can learn a new selection while the settings window is open.
        var latest = Preferences.load()
        update(&latest)
        latest.save()
        prefs = latest
    }

    private func setting<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { prefs[keyPath: key] }, set: { value in
            change { $0[keyPath: key] = value }
        })
    }

    var body: some View {
        let trimmed = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        let kana = trimmed.applyingTransform(.hiraganaToKatakana, reverse: true) ?? trimmed
        let surface = word.trimmingCharacters(in: .whitespacesAndNewlines)
        TabView {
            Form {
                Section("ライブ変換") {
                    Toggle("入力中に変換する", isOn: setting(\.live))
                    Stepper("最後の打鍵から \(prefs.delay) ms 待つ", value: setting(\.delay), in: 0...500, step: 5)
                        .disabled(!prefs.live)
                    Toggle("Nagamochiで文脈に合う候補を2番目に表示", isOn: setting(\.contextSuggestions))
                        .disabled(!prefs.live)
                }
                Section("変換ショートカット") {
                    Toggle("Control + セミコロン / F8 で半角カタカナに変換", isOn: $halfKatakana)
                }
                Section("入力補助") {
                    Toggle("打ち間違いの修正候補を表示", isOn: setting(\.suggestions))
                    Toggle("選び直した候補をこのMacで学習", isOn: setting(\.learning))
                    Toggle("3回選んだ修正をライブ変換で自動適用", isOn: setting(\.automatic))
                        .disabled(!prefs.learning || !prefs.suggestions || !prefs.live)
                    Text("自動修正の直後に Esc または Control + Z で元に戻し、同じ修正を除外します。")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("入力", systemImage: "keyboard") }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("読み（例 きょう）", text: $reading)
                    TextField("候補（例 京）", text: $word)
                }
                .textFieldStyle(.roundedBorder)
                HStack {
                    Button("先頭に固定") {
                        change {
                            $0.blocked[kana]?.remove(surface)
                            $0.fixed[kana] = surface
                        }
                    }
                    Button("除外") {
                        change {
                            if $0.fixed[kana] == surface { $0.fixed[kana] = nil }
                            $0.reject(kana, surface)
                        }
                    }
                }
                .disabled(kana.isEmpty || surface.isEmpty)
                List {
                    ForEach(prefs.fixed.keys.sorted(), id: \.self) { key in
                        row("固定", key, prefs.fixed[key] ?? "") { change { $0.fixed[key] = nil } }
                    }
                    ForEach(prefs.blocked.keys.sorted(), id: \.self) { key in
                        ForEach((prefs.blocked[key] ?? []).sorted(), id: \.self) { value in
                            row("除外", key, value) { change { $0.blocked[key]?.remove(value) } }
                        }
                    }
                    ForEach(prefs.learned.keys.sorted(), id: \.self) { key in
                        if let choice = prefs.learned[key] {
                            let reading = String(key.prefix { $0 != ":" })
                            let kind = choice.typo ? "誤打" : key == reading ? "学習" : "文脈"
                            row("\(kind) \(choice.count)回", reading, choice.text) { change { $0.learned[key] = nil } }
                        }
                    }
                }
                .overlay {
                    if prefs.fixed.isEmpty && prefs.learned.isEmpty && prefs.blocked.values.allSatisfy(\.isEmpty) {
                        Text("登録された候補はありません").foregroundStyle(.secondary)
                    }
                }
                Button("学習履歴を消去…") { confirmClear = true }
                    .disabled(prefs.learned.isEmpty)
                    .alert("学習した候補をすべて消去しますか？", isPresented: $confirmClear) {
                        Button("消去", role: .destructive) { change { $0.learned.removeAll() } }
                        Button("キャンセル", role: .cancel) {}
                    } message: { Text("固定と除外の設定は残ります。") }
            }
            .padding()
            .tabItem { Label("辞書と学習", systemImage: "book") }
        }
        .padding()
        .frame(width: 520, height: 410)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            prefs = Preferences.load()
        }
    }

    private func row(_ kind: String, _ key: String, _ value: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(kind).foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
            Text(key)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Text(value)
            Spacer()
            Button("削除", action: remove).buttonStyle(.borderless)
        }
    }
}
