import Foundation
import NetSwitchCore

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Commands {
    static let select = "/usr/sbin/scselect"
    static let setup = "/usr/sbin/networksetup"
    static func run(_ path: String, _ arguments: [String] = []) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = trimmed(String(decoding: data, as: UTF8.self))
        guard process.terminationStatus == 0 else { throw Failure(output.isEmpty ? "\(path) (\(process.terminationStatus))" : output) }
        return output
    }
    static func locations() throws -> [Location] {
        let list = Location.parse(try run(select))
        guard list.contains(where: \.current) else { throw Failure(L("Could not read the current network location.")) }
        return list
    }
    enum SwitchOutcome { case unchanged, stale, switched }

    static func switchTo(_ target: UUID, ifStill valid: () -> Bool = { true }) throws -> SwitchOutcome {
        let list = try locations()
        guard let location = list.first(where: { $0.id == target }) else {
            throw Failure(L("The target location no longer exists."))
        }
        if location.current { return .unchanged }
        guard valid() else { return .stale }
        _ = try run(select, [target.uuidString])
        guard try locations().first(where: \.current)?.id == target else {
            throw Failure(L("macOS did not activate the target location."))
        }
        return .switched
    }

    static func quote(_ argument: String) -> String {
        "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static func line(_ executable: String, _ args: [String]) -> String {
        ([executable] + args).map(quote).joined(separator: " ")
    }

    static func administer(_ lines: [String], original: Location) throws {
        try privileged(scriptPrefix(original) + lines.joined(separator: "\n"))
    }

    static func applyNetwork(_ draft: NetworkDraft, replacing baseline: NetworkDraft,
                             target: Location, original: Location,
                             execute: (String) throws -> Void = privileged) throws {
        guard let writes = draft.commands, let restores = baseline.commands,
              let checks = draft.shellChecks(), let oldChecks = baseline.shellChecks(),
              let exactBaseline = baseline.shellSnapshotGuard(),
              draft.serviceID == baseline.serviceID else {
            throw Failure(L("The original Wi-Fi settings cannot be recovered safely."))
        }
        let steps = zip(writes.indices, writes).map { index, write in
            RecoveryPlan.Step(apply: write, verify: checks[index], undo: restores[index], verifyUndo: oldChecks[index])
        }
        let expected = activeGuard(target)
        let serviceGuard = baseline.shellServiceGuard(in: target)
        let guardTarget = expected + " && " + serviceGuard
        var script = scriptPrefix(original)
        script += """
        finish() {
          result=$?
          trap - EXIT
          if command -v rollback >/dev/null; then rollback "$result"; fi
          if [ "$(active)" = \(quote(target.id.uuidString)) ] && [ "$(active)" != \(quote(original.id.uuidString)) ]; then
            \(line(select, [original.id.uuidString])) >/dev/null 2>&1 || :
          fi
          if ! (\(activeGuard(original))); then echo 'NETSWITCH_LOCATION_NOT_RESTORED' >&2; exit 1; fi
          exit "$result"
        }
        trap finish EXIT
        trap 'exit 1' HUP INT TERM

        """
        if target.id != original.id { script += line(select, [target.id.uuidString]) + "\n" }
        script += "(\(guardTarget)) && (\(exactBaseline)) && (\(oldChecks.joined(separator: " && "))) || { echo 'NETSWITCH_BASELINE_CHANGED' >&2; exit 1; }\n"
        script += RecoveryPlan.script(steps: steps, guardTarget: guardTarget)

        do { try execute(script) }
        catch {
            let detail = error.localizedDescription
            let current = (try? locations())?.first(where: \.current)?.name ?? "—"
            var messages: [String] = []
            if detail.contains("NETSWITCH_BASELINE_CHANGED") {
                messages.append(L("The Wi-Fi configuration changed before writing. Reload and try again."))
            }
            if detail.contains("NETSWITCH_RECOVERED") {
                messages.append(F("Could not save %@. Previous IP and DNS settings were restored.", target.name))
            }
            if detail.contains("NETSWITCH_RECOVERY_STEP_1") {
                messages.append(F("IPv4 recovery could not be verified for %@. Check it in Network settings.", target.name))
            }
            if detail.contains("NETSWITCH_RECOVERY_STEP_2") {
                messages.append(F("DNS recovery could not be verified for %@. Check it in Network settings.", target.name))
            }
            if detail.contains("NETSWITCH_LOCATION_NOT_RESTORED") {
                messages.append(F("Could not restore %@. Active location: %@.", original.name, current))
            }
            throw Failure((messages + [detail]).joined(separator: "\n"))
        }
    }

    private static func activeGuard(_ location: Location) -> String {
        "[ \"$(active)\" = \(quote(location.id.uuidString)) ]"
    }

    private static func scriptPrefix(_ original: Location) -> String {
        """
        set -eu
        export LC_ALL=C
        active() { /usr/sbin/scselect | /usr/bin/awk '$1 == "*" {print toupper($2)}'; }
        \(activeGuard(original)) || { echo 'Network location changed while waiting for authorization.' >&2; exit 1; }

        """
    }

    private static func privileged(_ script: String) throws {
        _ = try run("/usr/bin/osascript", [
            "-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
            "-e", "end run", script
        ])
    }
}
