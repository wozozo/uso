import InputMethodKit
import UsoCore

let bundle = Bundle.main
guard let identifier = bundle.bundleIdentifier,
      let connection = bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String,
      let resources = bundle.resourceURL,
      let table = try? Romaji(url: resources.appendingPathComponent("romaji.tsv")) else {
    NSLog("Uso: missing bundle metadata or romaji table")
    exit(1)
}

let app = NSApplication.shared
if CommandLine.arguments.contains("--settings") {
    Settings.show()
    _ = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                      object: app.keyWindow, queue: .main) { _ in
        exit(0)
    }
    app.run()
    exit(0)
}

let romaji = table
let converter = Converter(path: resources.appendingPathComponent("nano").path)
guard let server = IMKServer(name: connection, bundleIdentifier: identifier) else {
    NSLog("Uso: cannot start InputMethodKit")
    exit(1)
}
let candidatePanel = CandidatePanel()
app.run()
