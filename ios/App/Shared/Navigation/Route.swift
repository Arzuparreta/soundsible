import SoundsibleContract

/// Every place the app can navigate to.
enum Route: Hashable, Identifiable {
    case collection(CollectionSection, title: String)
    case playlist(Ref, title: String)
    case album(Ref, title: String)
    case artist(Ref, title: String)
    case podcastShow(Ref, title: String)
    /// An entity page of any other kind the station serves.
    case entity(Ref, title: String)
    case djWorkspace
    /// A tab-bar destination reached from somewhere else (Library, Settings, a deep link).
    case destination(AppTabID)
    case settings

    var id: Self { self }

    /// The entity page for `ref`, typed by its prefix.
    static func page(_ ref: Ref, title: String) -> Route {
        if ref.hasPrefix("album:") { return .album(ref, title: title) }
        if ref.hasPrefix("artist:") { return .artist(ref, title: title) }
        if ref.hasPrefix("podcast:") || ref.hasPrefix("show:") { return .podcastShow(ref, title: title) }
        return .entity(ref, title: title)
    }
}
