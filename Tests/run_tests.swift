import AppKit
import Foundation

@main
struct TestRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passed += 1
            print("  ✓ \(message)")
        } else {
            failed += 1
            fputs("  ✗ FAILED: \(message)\n", stderr)
        }
    }

    static func main() throws {

print("=== 1. Log Parser Tests ===")

// Real macOS 15.8.2 runningboardd NDJSON line
let rbNDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/runningboardd","subsystem":"com.apple.runningboard","eventMessage":"Checking PreventLaunch: global:0 exPath:\/Applications\/newtype Workstation.app\/Contents\/MacOS\/newtype Workstation predicates:(null) allow:(null)"}"#
let rbEvent = GatekeeperLogParser.parseNDJSONLine(rbNDJSON)
expect(
    rbEvent == .preventLaunch(
        executablePath: "/Applications/newtype Workstation.app/Contents/MacOS/newtype Workstation",
        appPath: "/Applications/newtype Workstation.app"
    ),
    "Parses runningboardd PreventLaunch with spaces in app name"
)

// Nested helper .app inside Electron bundle should resolve to outer .app
let helperPath = "/Applications/My Electron App.app/Contents/Frameworks/My Electron App Helper.app/Contents/MacOS/My Electron App Helper"
expect(
    GatekeeperLogParser.extractAppBundlePath(fromExecutablePath: helperPath) == "/Applications/My Electron App.app",
    "Resolves nested helper executable to outermost .app bundle"
)

// Chinese app name in ~/Downloads
let cnMsg = "Checking PreventLaunch: global:0 exPath:/Users/demo/Downloads/测试应用 2.0.app/Contents/MacOS/App predicates:(null) allow:(null)"
expect(
    GatekeeperLogParser.extractPreventLaunchPath(from: cnMsg) == "/Users/demo/Downloads/测试应用 2.0.app/Contents/MacOS/App",
    "Parses Chinese characters and spaces in exPath"
)

// Real macOS 15.8.2 syspolicyd Prompt shown (first launch with bundle_id)
let prompt1NDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/syspolicyd","subsystem":"com.apple.syspolicy.exec","eventMessage":"Prompt shown (6, 0), waiting for response: PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: pro.newtype.workstation), (bundle_id: pro.newtype.workstation)"}"#
if case .promptShown(let p1) = GatekeeperLogParser.parseNDJSONLine(prompt1NDJSON) {
    expect(p1.promptCode == 6, "Extracts promptCode = 6")
    expect(p1.pathHash == "8d1d7d02698d59ea", "Extracts pathHash = 8d1d7d02698d59ea")
    expect(p1.teamId == nil, "Treats (null) team as nil")
    expect(p1.bundleId == "pro.newtype.workstation", "Extracts bundle_id = pro.newtype.workstation")
} else {
    expect(false, "Failed to parse first Prompt shown NDJSON")
}

// Real macOS 15.8.2 syspolicyd Prompt shown (second launch with bundle_id == (null))
let prompt2NDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/syspolicyd","subsystem":"com.apple.syspolicy.exec","eventMessage":"Prompt shown (6, 0), waiting for response: PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: (null)), (bundle_id: (null))"}"#
if case .promptShown(let p2) = GatekeeperLogParser.parseNDJSONLine(prompt2NDJSON) {
    expect(p2.promptCode == 6 && p2.pathHash == "8d1d7d02698d59ea" && p2.bundleId == nil, "Parses second Prompt shown with (null) bundle_id")
} else {
    expect(false, "Failed to parse second Prompt shown NDJSON")
}

// Real macOS 15.8.2 syspolicyd GK evaluateScanResult
let scanNDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/syspolicyd","subsystem":"com.apple.syspolicy.exec","eventMessage":"GK evaluateScanResult: 0, PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: pro.newtype.workstation), (bundle_id: pro.newtype.workstation), 1, 0, 1, 0, 0, 0, 0"}"#
if case .scanResult(let s) = GatekeeperLogParser.parseNDJSONLine(scanNDJSON) {
    expect(s.scanResult == 0 && s.pathHash == "8d1d7d02698d59ea" && s.bundleId == "pro.newtype.workstation", "Parses GK evaluateScanResult")
} else {
    expect(false, "Failed to parse GK evaluateScanResult NDJSON")
}

// Real macOS 15.8.2 syspolicyd Gatekeeper prompt dismissal events
let breadcrumbNDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/syspolicyd","subsystem":"com.apple.syspolicy.exec","eventMessage":"Adding Gatekeeper denial breadcrumb (open): PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: (null)), (bundle_id: (null))"}"#
expect(
    GatekeeperLogParser.parseNDJSONLine(breadcrumbNDJSON) == .promptCompleted(pathHash: "8d1d7d02698d59ea"),
    "Parses Adding Gatekeeper denial breadcrumb with pathHash"
)
let completedNDJSON = #"{"eventType":"logEvent","processImagePath":"\/usr\/libexec\/syspolicyd","subsystem":"com.apple.syspolicy.exec","eventMessage":"Code evaluation completed: 2"}"#
expect(
    GatekeeperLogParser.parseNDJSONLine(completedNDJSON) == .promptCompleted(pathHash: nil),
    "Parses Code evaluation completed event"
)

print("\n=== 2. Correlator Tests ===")
let correlator = GatekeeperCorrelator(windowSeconds: 30)
let t0 = Date()
correlator.recordLaunch(
    executablePath: "/Applications/newtype Workstation.app/Contents/MacOS/newtype Workstation",
    appPath: "/Applications/newtype Workstation.app",
    bundleId: "pro.newtype.workstation",
    at: t0
)
let promptA = GatekeeperPromptLog(
    promptCode: 6,
    promptFlags: "0",
    pathHash: "8d1d7d02698d59ea",
    teamId: nil,
    signingId: "pro.newtype.workstation",
    bundleId: "pro.newtype.workstation",
    timestamp: t0.addingTimeInterval(1.5)
)
let resolvedA = correlator.resolveAppPath(
    for: promptA,
    hasQuarantine: { $0 == "/Applications/newtype Workstation.app" },
    urlsForBundleId: { _ in [] },
    fallbackRecentQuarantined: { nil }
)
expect(resolvedA == "/Applications/newtype Workstation.app", "Layer 1 correlates by bundle_id + runningboardd launch")

// Second prompt 40s later with null bundle_id and no runningboardd entry should still resolve via pathHash cache!
let promptB = GatekeeperPromptLog(
    promptCode: 6,
    promptFlags: "0",
    pathHash: "8d1d7d02698d59ea",
    teamId: nil,
    signingId: nil,
    bundleId: nil,
    timestamp: t0.addingTimeInterval(40)
)
let resolvedB = correlator.resolveAppPath(
    for: promptB,
    hasQuarantine: { $0 == "/Applications/newtype Workstation.app" },
    urlsForBundleId: { _ in [] },
    fallbackRecentQuarantined: { nil }
)
expect(resolvedB == "/Applications/newtype Workstation.app", "Layer 4 resolves repeated launch via cached pathHash")

// Bundle ID fallback when no runningboardd launch recorded
let correlator2 = GatekeeperCorrelator(windowSeconds: 30)
let resolvedC = correlator2.resolveAppPath(
    for: promptA,
    hasQuarantine: { $0 == "/Applications/Fallback.app" },
    urlsForBundleId: { $0 == "pro.newtype.workstation" ? ["/Applications/Fallback.app"] : [] },
    fallbackRecentQuarantined: { nil }
)
expect(resolvedC == "/Applications/Fallback.app", "Layer 3 resolves via NSWorkspace bundle_id lookup")

print("\n=== 3. Shell Escaper Tests ===")
let trickyPath = "/Applications/Bob's \"App\" $(whoami) `id`\\test.app"
let quoted = ShellEscaper.shellQuote(trickyPath)
expect(quoted == "'/Applications/Bob'\"'\"'s \"App\" $(whoami) `id`\\test.app'", "Shell-quotes single quotes and metacharacters safely")
let asLiteral = ShellEscaper.appleScriptStringLiteral("echo \(quoted)")
expect(asLiteral.contains("\\\""), "Escapes double quotes in AppleScript string literal")

print("\n=== 4. Real xattr Integration Tests ===")
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("UnquarantineTest-\(UUID().uuidString)")
let fakeApp = tempDir.appendingPathComponent("Demo's App.app")
try FileManager.default.createDirectory(at: fakeApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
try Data("#!/bin/sh\n".utf8).write(to: fakeApp.appendingPathComponent("Contents/MacOS/Demo"))

let setRes = QuarantineService.shared.runProcess("/usr/bin/xattr", arguments: ["-w", "com.apple.quarantine", "0081;00000000;Test;", fakeApp.path], timeout: 5)
expect(setRes.exitCode == 0, "Sets test com.apple.quarantine on temp .app with quote and space")
expect(QuarantineService.shared.hasQuarantineAttribute(at: fakeApp.path) == true, "Detects com.apple.quarantine via getxattr")
expect(QuarantineService.shared.isOnReadOnlyVolume(path: fakeApp.path) == false, "Recognizes temp volume as writable")

let rmRes = QuarantineService.shared.removeQuarantine(at: fakeApp.path)
if case .success = rmRes {
    expect(true, "removeQuarantine returns .success")
} else {
    expect(false, "removeQuarantine failed: \(rmRes)")
}
expect(QuarantineService.shared.hasQuarantineAttribute(at: fakeApp.path) == false, "Verifies com.apple.quarantine is completely removed")
try? FileManager.default.removeItem(at: tempDir)

print("\n=== 5. Read-Only Live Scan Verification ===")
let scanned = QuarantineService.shared.scanBlockedQuarantinedApps()
print("  Found \(scanned.count) blocked quarantined app(s) in /Applications & ~/Applications:")
for app in scanned {
    print("    - \(app.appName): \(app.appPath) [\(app.assessment.detailText)]")
}
expect(scanned.allSatisfy { $0.assessment.isBlocked }, "All scanned apps report blocked Gatekeeper status")

print("\n=== Summary: \(passed) passed, \(failed) failed ===")
exit(failed == 0 ? 0 : 1)
    }
}
