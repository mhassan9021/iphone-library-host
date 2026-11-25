import Foundation

/// What the TV's "Connect with QR" code encodes, and what it expects back.
/// Observed in the TV package (library-qr.js, app version 0.1.145) and
/// re-implemented independently:
///   QR content: https://morph-tv.com/q/library#v=1&tv=<private IPv4>&token=<32 lowercase hex>
///   The TV then GETs http://<phone-ip>:8787/morph-library/q_<token> across its subnet
///   and expects HTTP 200 with:
///   {"format":"morph-games-library-pair","version":1,"token":"<same>","path":"/<32 hex>/catalog.json"}
struct LibraryQR {
    /// Pairing token the TV will ask our server for.
    let token: String
    /// The TV's own address, for display only. We never make requests to it.
    let tvAddress: String
}

enum LibraryQRError: Error, CustomStringConvertible {
    case notLibraryQR
    var description: String { "That QR code is not a Morph TV library code." }
}

enum QRPair {
    /// Strictly parses a scanned code. Anything that is not exactly the expected TV
    /// library link is rejected, so a stray QR can neither arm pairing nor point the
    /// phone at an arbitrary address.
    static func parse(_ raw: String) throws -> LibraryQR {
        guard let c = URLComponents(string: raw),
              c.scheme == "https",
              c.host == "morph-tv.com",
              c.path == "/q/library",
              c.user == nil, c.password == nil, c.port == nil, c.query == nil,
              let fragment = c.fragment else { throw LibraryQRError.notLibraryQR }
        var v: String?
        var tv: String?
        var token: String?
        for field in fragment.split(separator: "&") {
            let kv = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { throw LibraryQRError.notLibraryQR }
            switch kv[0] {
            case "v": v = kv[1]
            case "tv": tv = kv[1]
            case "token": token = kv[1]
            default: throw LibraryQRError.notLibraryQR
            }
        }
        guard v == "1", let tv = tv, isPrivateIPv4(tv),
              let token = token, isToken(token) else { throw LibraryQRError.notLibraryQR }
        return LibraryQR(token: token, tvAddress: tv)
    }

    /// The JSON body our server answers on /morph-library/q_<token> while pairing is armed.
    static func pairPayload(token: String, catalogToken: String) -> Data {
        Data("""
        {"format":"morph-games-library-pair","version":1,"token":"\(token)","path":"/\(catalogToken)/catalog.json"}
        """.utf8)
    }

    /// 32 lowercase hex characters, matching the TV's ^[a-f0-9]{32}$ rule.
    static func isToken(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Same private-range rule the TV applies to addresses it will contact.
    static func isPrivateIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4 else { return false }
        var n = [Int]()
        for part in parts {
            guard part.count <= 3, part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let value = Int(part), value <= 255 else { return false }
            n.append(value)
        }
        return n[0] == 10 || (n[0] == 192 && n[1] == 168) || (n[0] == 172 && n[1] >= 16 && n[1] <= 31)
    }
}
