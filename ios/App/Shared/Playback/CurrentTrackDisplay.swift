import SoundsibleContract
import SoundsibleCore

/// What to show for the playing item: the station file's own tags and
/// artwork once it has been edited, the item's otherwise.
struct CurrentTrackDisplay {
    let title: String
    let artist: String
    let artwork: MediaPath?
    let stationFile: CollectionSong?

    init(item: PlayableItem?, collection: SyncCollection?) {
        let stationFile = Self.editableStationFile(for: item, in: collection)
        self.stationFile = stationFile
        self.title = stationFile?.title ?? item?.title ?? ""
        self.artist = stationFile?.artist ?? item?.artist ?? ""
        if let stationFile, stationFile.artworkRevision != nil {
            self.artwork = collection?.fileArtwork(stationFile)
        } else {
            self.artwork = item?.artworkURL
        }
    }

    static func editableStationFile(for item: PlayableItem?, in collection: SyncCollection?) -> CollectionSong? {
        guard let item, let collection,
              let ref = item.stationFileRef ?? collection.itemRef(for: item) else { return nil }
        return collection.editableMusicFile(ref: ref, trackID: item.trackID)
    }
}
