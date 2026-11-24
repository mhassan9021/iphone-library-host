import Foundation

/// One game entry as the TV expects it. Independent implementation.
struct GameEntry: Encodable {
    let id: String
    let name: String
    let size: Int
    let url: String
    let cover: String?
}

struct CatalogDocument: Encodable {
    let format = "morph-games-library"
    let version = 1
    let games: [GameEntry]
}

/// A scanned file on disk, before URLs are assigned.
struct ScannedGame {
    let index: Int
    let name: String
    let fileURL: URL
    let size: Int
    let coverURL: URL?
}

enum CatalogError: Error { case tooLarge }

enum LibraryLimits {
    static let maxGameBytes = 512 * 1024 * 1024
    static let maxGames = 10_000
    static let maxCatalogBytes = 2 * 1024 * 1024
    static let allowedExtensions: Set<String> = ["chd", "nes", "md", "gen", "smd", "gba", "a26"]
}

enum LibraryScanner {
    /// Walks the chosen folder. Covers are looked up at <dir>/.covers/<game file name>.webp
    static func scan(root: URL) -> [ScannedGame] {
        let fm = FileManager.default
        guard let walker = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var found: [ScannedGame] = []
        for case let url as URL in walker {
            guard LibraryLimits.allowedExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size >= 1, size <= LibraryLimits.maxGameBytes else { continue }
            let cover = url.deletingLastPathComponent()
                .appendingPathComponent(".covers")
                .appendingPathComponent(url.lastPathComponent + ".webp")
            let hasCover = fm.fileExists(atPath: cover.path)
            found.append(ScannedGame(index: 0, name: url.lastPathComponent, fileURL: url,
                                     size: size, coverURL: hasCover ? cover : nil))
            if found.count >= LibraryLimits.maxGames { break }
        }
        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return found.enumerated().map {
            ScannedGame(index: $0.offset, name: $0.element.name, fileURL: $0.element.fileURL,
                        size: $0.element.size, coverURL: $0.element.coverURL)
        }
    }

    /// Builds the catalog JSON. `base` is e.g. http://192.168.1.20:8787/<token>
    static func catalogJSON(games: [ScannedGame], base: String) throws -> Data {
        let entries = games.map { g in
            GameEntry(id: "g\(g.index)", name: g.name, size: g.size,
                      url: "\(base)/g/\(g.index)",
                      cover: g.coverURL == nil ? nil : "\(base)/c/\(g.index)")
        }
        let data = try JSONEncoder().encode(CatalogDocument(games: entries))
        guard data.count <= LibraryLimits.maxCatalogBytes else { throw CatalogError.tooLarge }
        return data
    }
}
