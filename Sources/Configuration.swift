import Foundation
import Security
import SwiftUI

enum Vault {
    static func account(_ kind: String, origin: String) -> String {
        "\(kind):\((try? PortalAddress.validate(origin).absoluteString) ?? origin)"
    }

    static func read(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.serenegrace.cylibrarian",
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func save(_ data: Data?, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.serenegrace.cylibrarian",
            kSecAttrAccount as String: account,
        ]
        guard let data, !data.isEmpty else {
            let result = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw CanalaveError.configuration }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            guard SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess else {
                throw CanalaveError.configuration
            }
        } else if update != errSecSuccess { throw CanalaveError.configuration }
    }
}

struct Configuration: Codable, Equatable, Sendable {
    var origin = ""
    var contributor = ""
    var passwordFree = false
    var appearance = "system"
    var accent = "indigo"
    var developer = false
    var nsfw = false
    var paused = true
    var albumIDs: [String] = []
    var allAlbums = false
    var delayHours = 24.0
    var intervalHours = 6.0
    var allowCellular = false
    var includeVideos = true
    var includeNsfw: Bool { developer && nsfw }

    static func load() -> Configuration {
        guard let data = UserDefaults.standard.data(forKey: "configuration"),
              let value = try? JSONDecoder().decode(Configuration.self, from: data)
        else { return Configuration() }
        return value
    }

    func save() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "configuration")
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var configuration = Configuration.load()
    @Published var revision = UUID()
    @Published var error: String?
    private var connection: ArchiveAPI?

    var nsfw: Bool { configuration.includeNsfw }
    var colorScheme: ColorScheme? {
        configuration.appearance == "dark" ? .dark : configuration.appearance == "light" ? .light : nil
    }
    var accent: Color {
        switch configuration.accent {
        case "blue": .blue
        case "green": .green
        case "orange": .orange
        case "pink": .pink
        default: .indigo
        }
    }

    func api() throws -> ArchiveAPI {
        if let connection { return connection }
        let url = try PortalAddress.validate(configuration.origin)
        let password = configuration.passwordFree ? "" : String(data: Vault.read(Vault.account("password", origin: configuration.origin)) ?? Data(), encoding: .utf8) ?? ""
        let result = ArchiveAPI(origin: url, password: password, certificate: Vault.read(Vault.account("certificate", origin: configuration.origin)))
        connection = result
        return result
    }

    func save(_ value: Configuration, password: String) async throws {
        var value = value
        value.origin = try PortalAddress.validate(value.origin).absoluteString
        value.contributor = value.contributor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contributor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.delayHours >= 0, value.intervalHours >= 1
        else { throw CanalaveError.configuration }
        try Vault.save(value.passwordFree ? nil : Data(password.utf8), account: Vault.account("password", origin: value.origin))
        try value.save()
        if let connection { await connection.close() }
        connection = nil
        configuration = value
        revision = UUID()
        BackupCoordinator.schedule(value)
    }

    func report(_ value: Error) {
        guard !(value is CancellationError) else { return }
        error = value.localizedDescription
    }
}

