import PhotosUI
import SwiftUI
import UIKit

/// Dark-mode modal sheet for editing a saved track's cover art, song title, artist name, and album.
/// Saving writes REAL ID3v2.3 tags and renames `.mp3` files on disk so updates show up in the iOS Files app too.
struct EditTrackMetadataView: View {
    let item: LibraryTrackItem
    let onSave: (String, String, String, UIImage?, Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var titleText: String
    @State private var artistText: String
    @State private var albumText: String
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var removeExistingArtwork = false

    init(item: LibraryTrackItem, onSave: @escaping (String, String, String, UIImage?, Bool) -> Void) {
        self.item = item
        self.onSave = onSave
        _titleText = State(initialValue: item.title)
        _artistText = State(initialValue: item.artist == "SpinDeck Audio" || item.artist == "Unknown Artist" ? "" : item.artist)
        _albumText = State(initialValue: item.album ?? "")
    }

    private var previewImage: UIImage? {
        if let pickedImage { return pickedImage }
        if removeExistingArtwork { return nil }
        if let path = item.artworkPath {
            return UIImage(contentsOfFile: path)
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.08).ignoresSafeArea()

                Form {
                    // Cover Art Picker
                    Section {
                        VStack(spacing: 12) {
                            ZStack {
                                if let img = previewImage {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 148, height: 148)
                                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                                .stroke(Color.cyan.opacity(0.55), lineWidth: 1.5)
                                        )
                                } else {
                                    Image("SpinDeckLogo")
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 148, height: 148)
                                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                        .opacity(0.85)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                                .stroke(Color.white.opacity(0.18), lineWidth: 1)
                                        )
                                }
                            }
                            .shadow(color: .cyan.opacity(0.22), radius: 12)

                            HStack(spacing: 10) {
                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    Label("Choose Cover", systemImage: "photo.on.rectangle")
                                        .font(.system(size: 13, weight: .bold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color.cyan.opacity(0.22))
                                        .foregroundColor(.cyan)
                                        .clipShape(Capsule())
                                }

                                if previewImage != nil {
                                    Button(role: .destructive) {
                                        pickedImage = nil
                                        removeExistingArtwork = true
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                            .font(.system(size: 12, weight: .semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(Color.red.opacity(0.18))
                                            .foregroundColor(.red)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .listRowBackground(Color.clear)
                    } header: {
                        Text("COVER ART")
                    }

                    // Song Title, Artist & Album Fields
                    Section {
                        TextField("Song Title", text: $titleText)
                            .foregroundColor(.white)
                            .autocorrectionDisabled()
                            .listRowBackground(Color(white: 0.12))

                        TextField("Artist Name", text: $artistText)
                            .foregroundColor(.white)
                            .autocorrectionDisabled()
                            .listRowBackground(Color(white: 0.12))

                        TextField("Album (Optional)", text: $albumText)
                            .foregroundColor(.white)
                            .autocorrectionDisabled()
                            .listRowBackground(Color(white: 0.12))
                    } header: {
                        Text("TRACK INFO")
                    } footer: {
                        Text("Updates Library, Player, DJ Decks, and Lock Screen. For .mp3 files, SpinDeck also renames the real file and embeds ID3v2.3 tags + cover art so changes appear inside the iOS Files app.")
                            .foregroundColor(.gray)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Edit Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.gray)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(titleText, artistText, albumText, pickedImage, removeExistingArtwork)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .foregroundColor(.cyan)
                }
            }
            .onChange(of: selectedPhotoItem) { newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let uiImage = UIImage(data: data) {
                        await MainActor.run {
                            self.pickedImage = uiImage
                            self.removeExistingArtwork = false
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
