import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class MediaTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws { directory = try VaultFiles.temporary() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testFreePersonAndMediaQuotasAndPro() async throws {
        let vault = try makeVault()
        let person = try await addPerson("Nora", to: vault)
        for tag in 1...12 {
            let audio = try await AudioImport.prepare(fixture("Sample", "m4a"), testTag: tag + 100)
            XCTAssertEqual(try vault.save(audio, choice: .existing(person), note: "", date: nil, zone: nil), .saved)
        }
        let audio = try await AudioImport.prepare(fixture("Sample", "m4a"), testTag: 300)
        XCTAssertThrowsError(try vault.save(audio, choice: .new("Second"), note: "", date: nil, zone: nil)) {
            XCTAssertEqual($0 as? KeeperError, .personLimit)
        }
        var firstPhoto: MediaDraft?
        for index in 0..<10 {
            let url = try photo(index)
            let draft = try await MediaDraft.prepare(url, kind: .photo, person: person)
            XCTAssertEqual(try vault.saveMedia(draft), .saved)
            if index == 0 { firstPhoto = draft }
        }
        XCTAssertEqual(try vault.saveMedia(XCTUnwrap(firstPhoto)), .duplicate)
        let extraPhoto = try await MediaDraft.prepare(photo(10), kind: .photo, person: person)
        XCTAssertThrowsError(try vault.saveMedia(extraPhoto)) { XCTAssertEqual($0 as? KeeperError, .photoLimit) }

        let videoURL = try fixture("MediaVideo", "mp4")
        let video = try await MediaDraft.prepare(videoURL, kind: .video, person: person)
        XCTAssertEqual(try vault.saveMedia(video), .saved)
        XCTAssertEqual(try vault.saveMedia(video), .duplicate)
        let extraURL = directory.appendingPathComponent("another.mp4")
        var videoBytes = try Data(contentsOf: videoURL)
        videoBytes.append(contentsOf: [0, 0, 0, 8, 102, 114, 101, 101])
        try videoBytes.write(to: extraURL)
        let extraVideo = try await MediaDraft.prepare(extraURL, kind: .video, person: person)
        XCTAssertThrowsError(try vault.saveMedia(extraVideo)) { XCTAssertEqual($0 as? KeeperError, .videoLimit) }

        try vault.removeMedia(video.item.id, person: person)
        XCTAssertEqual(try vault.saveMedia(extraVideo), .saved)
        try vault.setPro(true)
        let second = try await addPerson("Second", to: vault)
        XCTAssertNotEqual(second, person)
        XCTAssertEqual(try vault.saveMedia(extraPhoto), .saved)
        XCTAssertEqual(try vault.saveMedia(video), .saved)
        XCTAssertEqual(try vault.state().media(for: person).count, 13)
        XCTAssertEqual(try vault.state().messages(for: person).count, 13)
    }

    func testMediaImportCopiesOriginalAndPosterAndUsesDateAndDuration() async throws {
        let vault = try makeVault()
        let person = try await addPerson("Nora", to: vault)
        let file = try photo(0)
        let date = Date(timeIntervalSince1970: 100)
        let draft = try await MediaDraft.prepare(file, kind: .photo, person: person, sourceDate: date)
        XCTAssertEqual(try vault.saveMedia(draft), .saved)
        try FileManager.default.removeItem(at: file)
        let saved = try XCTUnwrap(vault.state().media.first)
        XCTAssertEqual(saved.date, date)
        XCTAssertEqual(try VaultFiles.hash(vault.mediaURL(saved)), draft.item.hash)
        XCTAssertEqual(try VaultFiles.hash(vault.thumbnailURL(saved)), saved.posterHash)
        XCTAssertEqual(try vault.state().cover(for: XCTUnwrap(vault.state().people.first))?.id, saved.id)

        let video = try await MediaDraft.prepare(fixture("MediaVideo", "mp4"), kind: .video, person: person)
        XCTAssertEqual(try XCTUnwrap(video.item.duration), 1, accuracy: 0.1)
        XCTAssertFalse(video.poster.isEmpty)
        let bad = directory.appendingPathComponent("invalid.jpg")
        try Data([0, 1, 2]).write(to: bad)
        do {
            _ = try await MediaDraft.prepare(bad, kind: .photo, person: person)
            XCTFail("Non-image was accepted")
        } catch { XCTAssertEqual(error as? KeeperError, .mediaUnreadable) }
        try vault.removeMedia(saved.id, person: person)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.mediaURL(saved).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.thumbnailURL(saved).path))
    }

    func testMediaBackupRoundTripCoverPersonZipAndLegacyBackup() async throws {
        let source = try makeVault()
        let target = try makeVault()
        let person = try await addPerson("Nora", to: source)
        let photo = try await MediaDraft.prepare(fixture("MediaCover", "jpg"), kind: .photo, person: person)
        let video = try await MediaDraft.prepare(fixture("MediaVideo", "mp4"), kind: .video, person: person)
        XCTAssertEqual(try source.saveMedia(photo), .saved)
        XCTAssertEqual(try source.saveMedia(video), .saved)
        try source.setCover(photo.item.id, person: person)
        XCTAssertThrowsError(try source.exportPerson(person)) { XCTAssertEqual($0 as? KeeperError, .proRequired) }
        try source.setPro(true)
        let personZip = try source.exportPerson(person)
        let zip = try ZipArchive.Reader(personZip.url)
        XCTAssertEqual(try zip.bytes(Packages.path(photo.item)), try Data(contentsOf: photo.url))
        XCTAssertEqual(try zip.bytes(Packages.path(video.item)), try Data(contentsOf: video.url))

        let backup = try source.exportFull()
        XCTAssertEqual(backup.stamp?.media, 2)
        let draft = try await target.previewRestore(backup.url)
        XCTAssertEqual(draft.index.version, 2)
        XCTAssertEqual(draft.plan.added, 3)
        XCTAssertEqual(try target.restore(draft).added, 3)
        let local = try target.state()
        XCTAssertEqual(local.media(for: person), try source.state().media(for: person))
        XCTAssertEqual(local.people.first?.coverHash, photo.item.hash)
        XCTAssertEqual(try VaultFiles.hash(target.mediaURL(video.item)), video.item.hash)
        XCTAssertEqual(try VaultFiles.hash(target.thumbnailURL(video.item)), video.item.posterHash)
        let duplicate = try await target.previewRestore(backup.url)
        XCTAssertEqual(duplicate.plan.duplicates, 3)
        _ = try await addPerson("Second", to: source)
        let twoPeople = try source.exportFull()
        let overQuota = try await target.previewRestore(twoPeople.url)
        XCTAssertThrowsError(try target.restore(overQuota)) { XCTAssertEqual($0 as? KeeperError, .personLimit) }
        XCTAssertEqual(try target.state().people.count, 1)

        let oldLibrary = try makeVault()
        _ = try await addPerson("Legacy backup", to: oldLibrary)
        let old = try oldLibrary.state()
        let legacy = PackageIndex(kind: .backup, people: old.people, messages: old.messages, aliases: old.aliases)
        let bundle = try Packages.make(legacy, in: VaultFiles.temporary(),
                                       blobs: oldLibrary.root.appendingPathComponent("Originals"))
        let newLibrary = try makeVault()
        let legacyDraft = try await newLibrary.previewRestore(bundle.url)
        XCTAssertEqual(legacyDraft.index.version, 1)
        XCTAssertEqual(try newLibrary.restore(legacyDraft).added, 1)
        XCTAssertEqual(try newLibrary.state().people.first?.name, "Legacy backup")
    }

    func testBackupRejectsTamperedMediaBeforeRestore() async throws {
        let source = try makeVault()
        let target = try makeVault()
        let person = try await addPerson("Nora", to: source)
        let photo = try await MediaDraft.prepare(fixture("MediaPhoto", "jpg"), kind: .photo, person: person)
        XCTAssertEqual(try source.saveMedia(photo), .saved)
        try source.setPro(true)
        let backup = try source.exportFull()
        let valid = try ZipArchive.Reader(backup.url)
        let path = Packages.path(photo.item)
        let tampered = directory.appendingPathComponent("tampered.zip")
        let other = try fixture("MediaCover", "jpg")
        let entries = try valid.entries.keys.sorted().map { name in
            ZipArchive.Entry(name: name, payload: name == path ? .file(other) : .bytes(try valid.bytes(name)))
        }
        try ZipArchive.write(entries, to: tampered)
        do {
            _ = try await target.previewRestore(tampered)
            XCTFail("A media file whose hash differs from the manifest was accepted")
        } catch { XCTAssertEqual(error as? KeeperError, .badPackage) }
        XCTAssertTrue(try target.state().media.isEmpty)
    }

    private func makeVault() throws -> Vault {
        try Vault(root: directory.appendingPathComponent(UUID().uuidString))
    }

    private func addPerson(_ name: String, to vault: Vault) async throws -> UUID {
        let audio = try await AudioImport.prepare(fixture("Sample", "m4a"), testTag: name.utf8.reduce(0) { $0 + Int($1) })
        XCTAssertEqual(try vault.save(audio, choice: .new(name), note: "", date: nil, zone: nil), .saved)
        return try XCTUnwrap(vault.state().lastPerson)
    }

    private func fixture(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    }

    private func photo(_ index: Int) throws -> URL {
        let url = directory.appendingPathComponent("photo-\(index).jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: CGFloat(index) / 12, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = try XCTUnwrap(context.makeImage())
        let jpeg = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(jpeg, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(jpeg))
        return url
    }
}
