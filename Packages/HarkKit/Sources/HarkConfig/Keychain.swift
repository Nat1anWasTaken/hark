import Foundation
import Security

/// API keys, one per provider.
public enum Keychain {
    private static func query(_ id: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "tw.nath.hark", kSecAttrAccount: id]
    }

    public static func key(for id: String) -> String? {
        var q = query(id)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    /// An empty key removes it.
    public static func set(_ key: String, for id: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var status: OSStatus
        if key.isEmpty {
            status = SecItemDelete(query(id) as CFDictionary)
            if status == errSecItemNotFound { status = errSecSuccess }
        } else {
            let value = [kSecValueData: Data(key.utf8)] as CFDictionary
            status = SecItemUpdate(query(id) as CFDictionary, value)
            if status == errSecItemNotFound {
                var q = query(id)
                q[kSecValueData] = Data(key.utf8)
                q[kSecAttrLabel] = "Hark（\(id)）"
                status = SecItemAdd(q as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "無法存取鑰匙圈：\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")",
            ])
        }
    }
}
