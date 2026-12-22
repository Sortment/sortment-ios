#if canImport(UIKit)
import UIKit

/// Loads https images for messages with a small memory cache. Main thread only.
enum ImageLoader {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    /// Hides the view when the image can't be loaded.
    static func load(_ url: String, into view: UIImageView) {
        view.accessibilityIdentifier = url
        if let cached = cache.object(forKey: url as NSString) {
            view.image = cached
            return
        }
        guard let link = URL(string: url) else {
            view.isHidden = true
            return
        }
        session.dataTask(with: link) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let image = ok ? data.flatMap { UIImage(data: $0) } : nil
            DispatchQueue.main.async {
                // The view may show another message by now.
                guard view.accessibilityIdentifier == url else { return }
                if let image = image {
                    cache.setObject(image, forKey: url as NSString, cost: data?.count ?? 0)
                    view.image = image
                } else {
                    view.isHidden = true
                }
            }
        }.resume()
    }
}
#endif
