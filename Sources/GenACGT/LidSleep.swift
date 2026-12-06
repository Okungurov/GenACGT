import Foundation
import os

/// Keeps a Mac awake with its lid shut, on the person's word: Performance › Keep Running With the Lid Closed. macOS sleeps a
/// laptop at the lid whatever an app asks for (a "prevent idle sleep" assertion does not stop it), so the switch is
/// `pmset -a disablesleep`, which needs an administrator: macOS asks for the password each time it is changed. Nothing turns
/// it on or off by itself, and the menu shows what the Mac is set to.
@MainActor @Observable
final class LidSleepState {
    static let shared = LidSleepState()
    /// Read in the background (`refresh`), never in a view's body: a Process waited for there aborted SwiftUI (AttributeGraph).
    private(set) var isOn = false

    func refresh() {
        Task.detached { let on = LidSleep.isOn; await MainActor.run { LidSleepState.shared.isOn = on } }
    }

    func set(_ on: Bool) {
        Task { @MainActor in
            if LidSleep.set(on) { isOn = on } else { refresh() }
        }
    }
}

enum LidSleep {
    private static let log = Logger(subsystem: "com.genacgt.app", category: "lid-sleep")

    /// Whether macOS has sleep disabled now (`pmset -g` says "SleepDisabled 1").
    nonisolated static var isOn: Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return false }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return out.split(separator: "\n").contains { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            return words.count >= 2 && words[0] == "SleepDisabled" && words[1] == "1"
        }
    }

    /// Sets it, after macOS's own password dialog. False when the person cancelled or it failed.
    @MainActor
    static func set(_ on: Bool) -> Bool {
        let script = "do shell script \"/usr/bin/pmset -a disablesleep \(on ? 1 : 0)\" with administrator privileges with prompt "
            + "\"GenACGT keeps this Mac awake with its lid closed while you choose.\""
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error {
            log.error("pmset disablesleep \(on ? 1 : 0) not set: \(error.description, privacy: .public)")
            return false
        }
        return true
    }
}
