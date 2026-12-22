import Foundation

/// How the SDK follows a link from a notification or an in-app message, when the app's own handler didn't take it.
enum LinkRoute: Equatable {
    /// One of the app's universal links: handed to the app as if the user had tapped it elsewhere,
    /// because iOS opens an app's own universal links in Safari when the app itself opens them.
    case universalLink
    /// A custom scheme or any other web link: opened by the system.
    case system
}

/**
 Where a link goes. `universalLinkHosts` are the app's Associated Domains
 hosts, such as `shop.example.com` or `*.example.com`; a wildcard also
 matches the domain itself, as Apple's does.
 */
func linkRoute(_ url: URL, universalLinkHosts: [String]) -> LinkRoute {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          let host = url.host?.lowercased(), !host.isEmpty
    else { return .system }
    let matches = universalLinkHosts.contains { pattern in
        let wanted = pattern.lowercased().trimmingCharacters(in: .whitespaces)
        if wanted.hasPrefix("*.") {
            let domain = String(wanted.dropFirst(2))
            return host == domain || host.hasSuffix("." + domain)
        }
        return host == wanted
    }
    return matches ? .universalLink : .system
}

/// A link worth following: a safe one (see `safeLink`) that parses. Empty, relative and script links are skipped.
func followableLink(_ link: String) -> URL? {
    safeLink(link).flatMap { URL(string: $0) }
}
