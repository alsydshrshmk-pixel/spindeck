import Foundation
import MediaPlayer
import UIKit
import UniformTypeIdentifiers

/// Presents native UIKit pickers directly from the topmost UIViewController,
/// avoiding SwiftUI `.fileImporter` greyed-out/unselectable file issues on iOS.
@MainActor
final class NativeMediaPickers: NSObject {
    static let shared = NativeMediaPickers()

    private var onFilePicked: ((Result<URL, Error>) -> Void)?
    private var onMediaPicked: ((Result<URL, Error>) -> Void)?
    private var activeDocumentPicker: UIDocumentPickerViewController?
    private var activeMediaPicker: MPMediaPickerController?

    private override init() {
        super.init()
    }

    func presentFilePicker(onResult: @escaping (Result<URL, Error>) -> Void) {
        onFilePicked = onResult

        // Use .data, .content, .audio, .movie so ALL files (mp3, m4a, wav, flac, ogg,
        // telegram/whatsapp downloads, unknown dyn.* extensions) are selectable and never greyed out,
        // while folders remain browsable normally.
        // asCopy: true lets iOS handle iCloud downloads and security-scoped access automatically.
        let types: [UTType] = [.data, .content, .audio, .audiovisualContent, .movie]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.modalPresentationStyle = .formSheet

        activeDocumentPicker = picker
        presentOnTop(picker)
    }

    func presentMusicLibraryPicker(onResult: @escaping (Result<URL, Error>) -> Void) {
        onMediaPicked = onResult

        let picker = MPMediaPickerController(mediaTypes: .music)
        picker.delegate = self
        picker.allowsPickingMultipleItems = false
        picker.showsCloudItems = false
        picker.showsItemsWithProtectedAssets = false
        picker.prompt = "Select a downloaded non-DRM song"
        picker.modalPresentationStyle = .formSheet

        activeMediaPicker = picker
        presentOnTop(picker)
    }

    private func presentOnTop(_ viewController: UIViewController) {
        guard let topVC = Self.topViewController() else {
            let err = NSError(
                domain: "SpinDeck",
                code: -100,
                userInfo: [NSLocalizedDescriptionKey: "Could not open picker window. Please try again."]
            )
            onFilePicked?(.failure(err))
            onFilePicked = nil
            onMediaPicked?(.failure(err))
            onMediaPicked = nil
            return
        }

        if let popover = viewController.popoverPresentationController {
            popover.sourceView = topVC.view
            popover.sourceRect = CGRect(
                x: topVC.view.bounds.midX,
                y: topVC.view.bounds.midY,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }

        topVC.present(viewController, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow }) ?? scenes.flatMap({ $0.windows }).first

        var current = keyWindow?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}

extension NativeMediaPickers: UIDocumentPickerDelegate {
    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let picked = urls.first
        Task { @MainActor in
            let callback = self.onFilePicked
            self.onFilePicked = nil
            self.activeDocumentPicker = nil
            if let picked {
                callback?(.success(picked))
            }
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            self.onFilePicked = nil
            self.activeDocumentPicker = nil
        }
    }
}

extension NativeMediaPickers: MPMediaPickerControllerDelegate {
    nonisolated func mediaPicker(_ mediaPicker: MPMediaPickerController, didPickMediaItems mediaItemCollection: MPMediaItemCollection) {
        let item = mediaItemCollection.items.first
        let assetURL = item?.assetURL
        let title = item?.title ?? "Music Track"
        let isCloud = item?.isCloudItem ?? false
        let isProtected = item?.hasProtectedAsset ?? false

        Task { @MainActor in
            mediaPicker.dismiss(animated: true)
            let callback = self.onMediaPicked
            self.onMediaPicked = nil
            self.activeMediaPicker = nil

            if let assetURL {
                callback?(.success(assetURL))
            } else if isProtected {
                callback?(.failure(NSError(
                    domain: "SpinDeck",
                    code: -101,
                    userInfo: [NSLocalizedDescriptionKey: "'\(title)' is DRM-protected (Apple Music streaming) and cannot be loaded. Use a local MP3/M4A/WAV file from Files."]
                )))
            } else if isCloud {
                callback?(.failure(NSError(
                    domain: "SpinDeck",
                    code: -102,
                    userInfo: [NSLocalizedDescriptionKey: "'\(title)' is not downloaded on this device. Download it first or choose a file from Files."]
                )))
            } else {
                callback?(.failure(NSError(
                    domain: "SpinDeck",
                    code: -103,
                    userInfo: [NSLocalizedDescriptionKey: "Could not access '\(title)'. Please import the song from Files instead."]
                )))
            }
        }
    }

    nonisolated func mediaPickerDidCancel(_ mediaPicker: MPMediaPickerController) {
        Task { @MainActor in
            mediaPicker.dismiss(animated: true)
            self.onMediaPicked = nil
            self.activeMediaPicker = nil
        }
    }
}
