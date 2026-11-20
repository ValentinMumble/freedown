import Foundation
import Photos
import SQLite3

/// Photos shot on film: scans from a lab or a film scanner, found by the scanner each file names in its details
/// (Photos reads them on import) and by the names labs give their files. An instant photo or a print photographed
/// with a phone carries the phone's details, so it is not found: the film album keeps those by hand.
enum Film {
    static let defaultAlbum = "Film"

    /// The album film photos go into: set in Settings, "Film" at first
    static var albumName: String {
        let name = UserDefaults.standard.string(forKey: Settings.Key.filmAlbum.rawValue)?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? defaultAlbum : name
    }

    /// Words in the make or model of lab and film scanners, lowercased
    private static let scannerWords = [
        "noritsu", "frontier", "ez controller", "pakon", "coolscan", "opticfilm", "plustek", "flextight", "imacon",
        "dimage scan", "reflecta", "pacific image", "perfection v",
    ]

    static func isScanner(make: String, model: String) -> Bool {
        let text = "\(make) \(model)".lowercased()
        if scannerWords.contains(where: text.contains) { return true }
        // Fuji's Frontier lab scanners call themselves SP-500, SP-2000, SP-3000; Fuji's cameras never start with SP-
        return text.contains("fuji") && model.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("SP-")
    }

    /// Names labs give scans: R1-09391-0025.jpg, 000097330002.jpg (Noritsu), CNV00012.JPG (Kodak Picture CD),
    /// and the halves Freedown splits half-frame scans into (_a, _b)
    static func isLabName(_ filename: String) -> Bool {
        let stem = (filename as NSString).deletingPathExtension
        return [#"^R\d-\d{5}-\d{3}[0-9A]"#, #"^\d{12}(_[ab])?$"#, #"^CNV\d{5}$"#].contains {
            stem.range(of: $0, options: .regularExpression) != nil
        }
    }

    /// The photos among `items` that are scans: their asset is in `scanned`, or their file has a lab's name
    static func find(_ items: [Item], scanned: Set<String>) -> Set<String> {
        Set(items.filter { $0.kind == .photo && (scanned.contains($0.uuid) || isLabName($0.filename)) }.map(\.id))
    }

    /// The assets whose file names a lab or film scanner, by UUID, from Photos' database. Empty without Full Disk
    /// Access: the file names still find most lab scans.
    nonisolated static func scannedUUIDs(_ database: URL = RecentlyDeleted.photosDatabase) -> Set<String> {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(connection)
            return []
        }
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 2000)
        var statement: OpaquePointer?
        let query = """
            SELECT a.ZUUID, e.ZCAMERAMAKE, e.ZCAMERAMODEL FROM ZASSET a JOIN ZEXTENDEDATTRIBUTES e ON e.ZASSET = a.Z_PK
            WHERE a.ZTRASHEDSTATE = 0 AND (e.ZCAMERAMAKE IS NOT NULL OR e.ZCAMERAMODEL IS NOT NULL)
            """
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        var found = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if isScanner(make: text(1), model: text(2)) { found.insert(text(0)) }
        }
        return found
    }

    // MARK: The album

    nonisolated static func album(named name: String) -> PHAssetCollection? {
        var found: PHAssetCollection?
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { album, _, stop in
            if album.localizedTitle == name {
                found = album
                stop.pointee = true
            }
        }
        return found
    }

    /// What the album holds, by local identifier; empty when there is no such album
    nonisolated static func members(ofAlbum name: String) -> Set<String> {
        guard let album = album(named: name) else { return [] }
        var ids = Set<String>()
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
        return ids
    }

    /// Adds the assets to the album, made first when there is none. Photos asks nothing: an album only links to
    /// its photos.
    nonisolated static func add(_ assets: [PHAsset], toAlbum name: String) async throws {
        let existing = album(named: name)
        try await PHPhotoLibrary.shared().performChanges {
            let request =
                existing.map { PHAssetCollectionChangeRequest(for: $0) }
                ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
            request?.addAssets(assets as NSArray)
        }
    }
}
