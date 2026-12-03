import AppKit

@main
enum JudeskMain {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = JudeskController()
        application.delegate = controller
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) {
            application.run()
        }
    }
}
