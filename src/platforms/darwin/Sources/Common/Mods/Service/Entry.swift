import Foundation
import ModsABI
import ModsHelperRuntime
import XPC

@main
enum Entry {
    static func main() {
        let listener = NSXPCListener.service()
        let delegate = ModsServiceListener()
        listener.delegate = delegate
        listener.resume()

        let session = sessionListener()
        withExtendedLifetime((listener, delegate, session)) {
            dispatchMain()
        }
    }

    private static func sessionListener() -> XPCListener? {
        guard #available(macOS 26.0, *) else { return nil }

        let service = ModsServiceIdentity.serviceIdentifier()
        let application = ModsServiceIdentity.applicationIdentifier()
        guard let requirement = ModsPeer.sessionRequirement(identifier: application) else {
            NSLog("Mods service session requirement unavailable; the connection path serves.")
            return nil
        }

        do {
            return try XPCListener(service: service, requirement: requirement) { request in
                ModsXPCSessionListener.accept(request)
            }
        } catch {
            NSLog("Mods service session listener unavailable: %@", String(describing: error))
            return nil
        }
    }
}
