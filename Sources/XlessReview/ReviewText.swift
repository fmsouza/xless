import Foundation

/// Text the rules look into: URLs and their hosts, and words in a listing.
enum ReviewText {
    static let urlCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")

    /// Every http and https URL in `text`, as written; trailing punctuation (`.`, `,`, `)`…) is not part of it.
    static func urls(in text: String) -> [String] {
        var out: [String] = []
        var rest = text[...]
        while let r = rest.range(of: "http") {
            let tail = rest[r.lowerBound...]
            guard tail.hasPrefix("http://") || tail.hasPrefix("https://") else { rest = rest[r.upperBound...]; continue }
            var url = String(tail.prefix { urlCharacters.contains($0) })
            while let last = url.last, ".,;:)]'!?".contains(last) { url.removeLast() }
            if url.count > (url.hasPrefix("https") ? 8 : 7) { out.append(url) }
            rest = rest[tail.index(tail.startIndex, offsetBy: max(url.count, 4))...]
        }
        return out
    }

    /// The host of an http(s) URL, lower case, without its port or the brackets of an IPv6 literal.
    static func host(of url: String) -> String? {
        guard let start = url.range(of: "://")?.upperBound else { return nil }
        var authority = url[start...].prefix { !"/?#".contains($0) }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        if authority.hasPrefix("[") { return authority.dropFirst().prefix { $0 != "]" }.lowercased() }
        let host = authority.prefix { $0 != ":" }.lowercased()
        return host.isEmpty ? nil : host
    }

    /// The four numbers of a dotted IPv4 address.
    static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let numbers = parts.compactMap { $0.count <= 3 && $0.allSatisfy(\.isASCII) ? Int($0) : nil }
        return numbers.count == 4 && numbers.allSatisfy({ (0...255).contains($0) }) ? numbers : nil
    }

    /// Why a host is one App Review cannot reach (this machine, a private network, a test or staging name); nil when it
    /// is none of those.
    static func unreachable(_ host: String) -> String? {
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "0.0.0.0" { return "this machine" }
        if let n = ipv4(host) {
            if n[0] == 127 { return "this machine" }
            if n[0] == 10 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168) { return "a private network" }
            if n[0] == 169 && n[1] == 254 { return "a link-local address" }
            return nil
        }
        for suffix in [".local", ".lan", ".internal", ".test", ".home.arpa"] where host.hasSuffix(suffix) { return "a local or test domain" }
        let labels = host.split(separator: ".")
        if labels.count > 2, labels.dropLast(2).contains(where: { ["staging", "stage", "stg", "dev", "qa", "uat", "test"].contains($0) }) {
            return "a staging or development server"
        }
        return nil
    }

    /// Whether `text` holds `phrase` as whole words, ignoring case.
    static func contains(_ text: String, word phrase: String) -> Bool {
        let lower = text.lowercased(), p = phrase.lowercased()
        var from = lower.startIndex
        while let r = lower.range(of: p, range: from..<lower.endIndex) {
            let before = r.lowerBound == lower.startIndex ? nil : lower[lower.index(before: r.lowerBound)]
            let after = r.upperBound == lower.endIndex ? nil : lower[r.upperBound]
            if !(before?.isLetter ?? false) && !(before?.isNumber ?? false) && !(after?.isLetter ?? false) && !(after?.isNumber ?? false) { return true }
            from = lower.index(after: r.lowerBound)
        }
        return false
    }
}
