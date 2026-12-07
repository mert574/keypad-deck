import AppKit

let launcher = Bundle.main.bundleURL
let app = launcher.deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
guard let identifier = Bundle(url: app)?.bundleIdentifier else { exit(1) }

let alreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
    $0.bundleURL?.resolvingSymlinksInPath() == app.resolvingSymlinksInPath()
}
if alreadyRunning { exit(0) }

let configuration = NSWorkspace.OpenConfiguration()
configuration.arguments = ["--background"]
configuration.activates = false
configuration.hides = true
NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
    exit(error == nil ? 0 : 1)
}
RunLoop.main.run()
