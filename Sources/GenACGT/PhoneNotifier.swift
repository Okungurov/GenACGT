import Foundation
import GenACGTKit

/// Messages to the person's own phone about a run (Settings › General › Phone): started, each quarter, finished or
/// failed, and a run that stands still. They go through the Messages app to the number or Apple ID typed there, so
/// nothing leaves the Mac by any other way. Off until the person turns it on.
@MainActor
enum PhoneNotifier {
    static let enabledKey = "phone.enabled", recipientKey = "phone.recipient"

    static var recipient: String? {
        // A test store (self-test, snapshots, seed data) shares the person's settings: its runs never message the phone.
        guard !Store.isOverridden else { return nil }
        let value = UserDefaults.standard.string(forKey: recipientKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UserDefaults.standard.bool(forKey: enabledKey) && value?.isEmpty == false ? value : nil
    }

    /// Sends `text` to the recipient, or says why it could not (the reason, nil when it went).
    @discardableResult
    static func send(_ text: String, to recipient: String) async -> String? {
        await Task.detached { () -> String? in
            let script = """
            on run argv
                tell application "Messages"
                    set theService to 1st account whose service type = iMessage
                    send (item 2 of argv) to participant (item 1 of argv) of theService
                end tell
            end run
            """
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            // The words and the address go as arguments, never inside the script.
            process.arguments = ["-e", script, recipient, text]
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = FileHandle.nullDevice
            do { try process.run() } catch { return error.localizedDescription }
            // Read before the wait: a tool that fills the pipe waits for its reader.
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            if message.contains("-1743") || message.contains("not allowed") {
                return "macOS did not let GenACGT control Messages. Allow it in System Settings › Privacy & Security › Automation."
            }
            return message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Messages did not send it." : message.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    static func tell(_ text: String) {
        guard let recipient else { return }
        Task { if let why = await send(text, to: recipient) { AppModel.log.error("phone message: \(why, privacy: .private)") } }
    }
}
