import Foundation

#if canImport(Security)
    import Security
#endif

public enum AssistantCredential {
    #if canImport(Security)
        private static let service = "dev.rebis.transform.assistant"

        public static func token(for endpoint: AssistantEndpoint) -> String? {
            var query = baseQuery(endpoint.origin)
            query[kSecReturnData as CFString] = true
            query[kSecMatchLimit as CFString] = kSecMatchLimitOne

            var item: CFTypeRef?
            let status = unsafe SecItemCopyMatching(query as CFDictionary, &item)
            guard status == errSecSuccess, let data = item as? Data else {
                if status != errSecItemNotFound {
                    log("assistant.credential.readFailed", status)
                }
                return nil
            }

            return String(data: data, encoding: .utf8)
        }

        @discardableResult
        public static func store(_ token: String, for endpoint: AssistantEndpoint) -> Bool {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                remove(for: endpoint)
                return true
            }

            let query = baseQuery(endpoint.origin)
            let data = Data(trimmed.utf8)
            let accessible = Self.accessibleClass()

            let updateStatus = SecItemUpdate(
                query as CFDictionary,
                [
                    kSecValueData as CFString: data,
                    kSecAttrAccessible as CFString: accessible,
                ] as CFDictionary,
            )
            let status: OSStatus
            if updateStatus == errSecItemNotFound {
                var item = query
                item[kSecValueData as CFString] = data
                item[kSecAttrAccessible as CFString] = accessible
                status = SecItemAdd(item as CFDictionary, nil)
            } else {
                status = updateStatus
            }
            if status != errSecSuccess {
                log("assistant.credential.storeFailed", status)
            }
            return status == errSecSuccess
        }

        public static func remove(for endpoint: AssistantEndpoint) {
            SecItemDelete(baseQuery(endpoint.origin) as CFDictionary)
        }

        private static func accessibleClass() -> CFString {
            switch SecurityPreferences.shared.taskPasswords {
            case .afterFirstUnlock:
                kSecAttrAccessibleAfterFirstUnlock

            case .whenUnlockedThisDeviceOnly:
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }

        private static func baseQuery(_ origin: String) -> [CFString: Any] {
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: origin,
            ]
        }

        private static func log(_ event: String, _ status: OSStatus) {
            Logs.emit(
                event,
                category: .app,
                level: .warning,
                fields: ["status": .integer(Int64(status))],
            )
        }
    #else
        public static func token(for _: AssistantEndpoint) -> String? { nil }

        @discardableResult
        public static func store(_: String, for _: AssistantEndpoint) -> Bool { true }

        public static func remove(for _: AssistantEndpoint) {}
    #endif
}
