#if DEBUG
import Foundation

enum DemoLibrary {
    static func sample() throws -> URL {
        guard Launch.testing, let url = Bundle.main.url(forResource: "Sample", withExtension: "m4a") else {
            throw KeeperError.storage
        }
        return url
    }

    static func populate(_ vault: Vault) async throws {
        guard try vault.state().messages.isEmpty else { return }
        let rows = [("mom", "birthday", 23), ("dad", "hello", 11), ("aunt", "sunday", 4)]
        var number = 0
        for (person, note, count) in rows.reversed() {
            let name = L.t("demo." + person)
            var id: UUID?
            for index in 0..<count {
                number += 1
                let draft = try await AudioImport.prepare(try sample(), testTag: number)
                let date = Date(timeIntervalSince1970: 1_794_000_000 - Double(index * 9_700_000))
                let text = index == 0 ? L.t("demo." + note) : L.t("demo.hello")
                _ = try vault.save(draft, choice: id.map(PersonChoice.existing) ?? .new(name), note: text,
                                   date: date, zone: "GMT", now: date, trackProgress: false)
                id = try vault.state().lastPerson
            }
        }
        let library = try vault.state()
        if let id = library.lastPerson, let first = library.messages(for: id).first { try vault.setStar(first.id) }
        try vault.recordBackup(.init(date: Date().addingTimeInterval(-12 * 86_400), people: 3, messages: 38))
    }

    static func importMedia(_ vault: Vault, person: UUID) async throws -> Int {
        guard Launch.testing else { throw KeeperError.storage }
        var count = 0
        let resources: [(String, String, MediaKind, Double)] = [
            ("MediaPhoto", "jpg", .photo, 1_950_000_000),
            ("MediaVideo", "mp4", .video, 1_900_000_000),
            ("MediaCover", "jpg", .photo, 1_850_000_000)
        ]
        for (name, ext, kind, timestamp) in resources {
            guard let source = Bundle.main.url(forResource: name, withExtension: ext) else { throw KeeperError.storage }
            let picked = try PickedMedia(copying: source)
            let draft = try await MediaDraft.prepare(picked.url, kind: kind, person: person,
                                                     sourceDate: Date(timeIntervalSince1970: timestamp))
            if try vault.saveMedia(draft) == .saved { count += 1 }
            withExtendedLifetime(picked) {}
        }
        return count
    }

    static func familyExample() async throws -> ExportFile {
        let root = try VaultFiles.temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault(root: root)
        let draft = try await AudioImport.prepare(try sample(), testTag: 991)
        _ = try vault.save(draft, choice: .new(L.t("demo.mom")), note: L.t("demo.sunday"),
                           date: Date(timeIntervalSince1970: 1_794_700_000), zone: "GMT", trackProgress: false)
        guard let message = try vault.state().messages.first else { throw KeeperError.storage }
        return try vault.exportMessage(message.id, family: true)
    }

    static func restoreExample() async throws -> ExportFile {
        let root = try VaultFiles.temporary()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try Vault(root: root)
        try vault.setPro(true)
        let draft = try await AudioImport.prepare(try sample(), testTag: 998)
        _ = try vault.save(draft, choice: .new(L.t("demo.aunt")), note: L.t("demo.hello"), date: nil, zone: nil)
        return try vault.exportFull()
    }
}
#endif
