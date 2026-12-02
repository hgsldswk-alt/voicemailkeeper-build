import AVKit
import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

final class PickedMedia: @unchecked Sendable {
    let directory: URL
    let url: URL

    init(copying source: URL) throws {
        let directory = try VaultFiles.temporary()
        let filename = VaultFiles.safeName(source.deletingPathExtension().lastPathComponent)
        let name = source.pathExtension.isEmpty ? filename : filename + "." + source.pathExtension
        let url = directory.appendingPathComponent(name)
        do {
            try VaultFiles.copy(source, to: url, limit: MediaDraft.sizeLimit, coordinate: false)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
        self.url = url
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct PickedPhoto: Transferable {
    let file: PickedMedia

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(file: try PickedMedia(copying: received.file))
        }
    }
}

struct PickedVideo: Transferable {
    let file: PickedMedia

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            Self(file: try PickedMedia(copying: received.file))
        }
    }
}

enum TimelineFilter: String, CaseIterable, Hashable {
    case all, audio, photo, video
}

enum TimelineEntry: Identifiable {
    case audio(Message)
    case media(MemoryMedia)

    var id: String {
        switch self {
        case .audio(let message): "audio:" + message.id.uuidString
        case .media(let item): "media:" + item.id.uuidString
        }
    }

    var date: Date {
        switch self {
        case .audio(let message): message.date
        case .media(let item): item.date
        }
    }
}

struct MemoryThumbnail: View {
    let url: URL
    let kind: MediaKind
    let width: CGFloat?
    let height: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .frame(width: width, height: height)
            .frame(maxWidth: width ?? .infinity)
            .background(Theme.tint)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: kind.symbol).font(.title2).foregroundStyle(Theme.accent)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityHidden(true)
            .task(id: url) {
                image = nil
                let pixelSize = width == nil ? 1200 : 240
                let loaded = await Task.detached(priority: .userInitiated) {
                    memoryImage(url, pixelSize: pixelSize)
                }.value
                if !Task.isCancelled { image = loaded }
            }
    }
}

struct MediaViewer: View {
    let item: MemoryMedia
    let url: URL
    let isCover: Bool
    let close: () -> Void
    let setCover: () -> Void
    let delete: () -> Void
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var confirming = false
    @Environment(\.scenePhase) private var phase
    let privacyEnabled: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L.date(item.date)).font(.subheadline)
                Spacer()
                IconControl(symbol: "xmark", label: L.t("close"), id: "media.close", color: .white, action: close)
            }
            Group {
                if let player {
                    VideoPlayer(player: player).accessibilityIdentifier("media.player")
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .accessibilityLabel(L.t("media.photo"))
                        .accessibilityIdentifier("media.fullPhoto")
                } else if failed {
                    Label(L.t("error.mediaUnreadable"), systemImage: "exclamationmark.circle")
                        .accessibilityIdentifier("media.unavailable")
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if item.kind == .photo {
                    Button(action: setCover) {
                        Label(L.t(isCover ? "media.coverSelected" : "media.setCover"),
                              systemImage: isCover ? "checkmark.circle" : "photo")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .disabled(isCover)
                    .accessibilityIdentifier("media.setCover")
                }
                Spacer()
                IconControl(symbol: "trash", label: L.t("delete"), id: "media.delete", color: .white) { confirming = true }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("media.viewer")
        .padding(.horizontal, 18)
        .background(Color.black, ignoresSafeAreaEdges: .all)
        .accessibilityHidden(privacyEnabled && phase != .active)
        .overlay { if privacyEnabled && phase != .active { Theme.paper.ignoresSafeArea() } }
        .task {
            if item.kind == .video {
                guard FileManager.default.isReadableFile(atPath: url.path) else { failed = true; return }
                let asset = AVURLAsset(url: url)
                guard (try? await asset.load(.isPlayable)) == true else { failed = true; return }
                guard !Task.isCancelled else { return }
                let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                self.player = player
                if phase == .active {
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    player.play()
                }
            } else {
                let result = await Task.detached(priority: .userInitiated) {
                    memoryImage(url, pixelSize: 2600)
                }.value
                guard !Task.isCancelled else { return }
                image = result
                failed = result == nil
            }
        }
        .onDisappear { player?.pause() }
        .onChange(of: phase) { _, value in if value != .active { player?.pause() } }
        .alert(L.t("delete.title"), isPresented: $confirming) {
            Button(L.t("delete"), role: .destructive) {
                player?.pause()
                delete()
            }
            .accessibilityIdentifier("media.confirmDelete")
            Button(L.t("cancel"), role: .cancel) { }
                .accessibilityIdentifier("media.cancelDelete")
        } message: { Text(L.t("media.deleteHelp")) }
    }
}

private func memoryImage(_ url: URL, pixelSize: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize
          ] as CFDictionary) else { return nil }
    return UIImage(cgImage: image)
}
