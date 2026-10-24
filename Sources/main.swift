import AppKit

// One binary: `beacon <command>` is the CLI; launched as the app (no arguments, or via `open`) it's the floating window.
let argv = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
let invokedAs = (CommandLine.arguments[0] as NSString).lastPathComponent
if invokedAs == "beacon" || !argv.isEmpty && !argv[0].hasPrefix("-NS") && !argv[0].hasPrefix("-Apple") {
    exit(cliMain(argv))
}

if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)                                                      // already running
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
