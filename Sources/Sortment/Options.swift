import Foundation

/// The app's version, sent with every event and used for `app_updated`.
public struct AppInfo: Equatable {
    public let version: String
    public let build: String?

    public init(version: String, build: String?) {
        self.version = version
        self.build = build
    }
}

/// Whether the user agreed to tracking.
public enum ConsentState: String {
    /// Events are stored and sent.
    case granted
    /// Nothing is stored or sent; events wait in memory until consent is given.
    case pending
    /// Nothing is stored or sent.
    case denied
}

/// What the SDK records by itself.
public struct AutoCapture: Equatable {
    /// `app_installed`, `app_updated`, `app_opened` and `app_backgrounded`.
    public var appLifecycle: Bool
    /// `deep_link_opened` for links passed to `Sortment.openURL`, with their UTM parameters as the campaign.
    public var deepLinks: Bool
    /// A session id on every event, and `session_started`.
    public var sessions: Bool

    public init(appLifecycle: Bool = true, deepLinks: Bool = true, sessions: Bool = true) {
        self.appLifecycle = appLifecycle
        self.deepLinks = deepLinks
        self.sessions = sessions
    }

    /// Records nothing by itself.
    public static let none = AutoCapture(appLifecycle: false, deepLinks: false, sessions: false)
}

/// How in-app messages look. Colors are `0xRRGGBB`.
public struct InAppTheme: Equatable {
    public var backgroundColor: UInt32
    public var textColor: UInt32
    public var mutedTextColor: UInt32
    public var accentColor: UInt32
    public var accentTextColor: UInt32
    /// In points.
    public var cornerRadius: Double
    /// Nil uses the system font.
    public var fontName: String?

    public init(
        backgroundColor: UInt32 = 0xFFFFFF,
        textColor: UInt32 = 0x111827,
        mutedTextColor: UInt32 = 0x4B5563,
        accentColor: UInt32 = 0x111827,
        accentTextColor: UInt32 = 0xFFFFFF,
        cornerRadius: Double = 12,
        fontName: String? = nil
    ) {
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.mutedTextColor = mutedTextColor
        self.accentColor = accentColor
        self.accentTextColor = accentTextColor
        self.cornerRadius = cornerRadius
        self.fontName = fontName
    }
}

public struct InAppOptions: Equatable {
    /// How often to look for new messages while the app is active; 0 turns polling off, the minimum is 30.
    public var pollIntervalSeconds: Int
    public var theme: InAppTheme
    /// Accessibility label of the close button.
    public var closeLabel: String

    public init(pollIntervalSeconds: Int = 300, theme: InAppTheme = InAppTheme(), closeLabel: String = "Close") {
        self.pollIntervalSeconds = pollIntervalSeconds
        self.theme = theme
        self.closeLabel = closeLabel
    }
}

public struct SortmentOptions: Equatable {
    public var apiHost: String
    /// Read from the app's Info.plist when nil.
    public var app: AppInfo?
    public var flushIntervalSeconds: Double
    /// Send as soon as this many events are waiting (at most 100).
    public var flushAt: Int
    public var maxQueueSize: Int
    /// Sends to try before an event is dropped.
    public var maxRetries: Int
    public var autoCapture: AutoCapture
    public var sessionTimeoutMinutes: Int
    /// Consent until the user chooses with `setConsent`.
    public var defaultConsent: ConsentState
    /// Redacts the values of password, token, card number and similar keys.
    public var maskSensitiveFields: Bool
    /// More keys to redact, matched without case.
    public var sensitiveFields: [String]
    public var inApp: InAppOptions
    /**
     The app's universal link hosts, as in its Associated Domains (`applinks:`),
     such as `shop.example.com` or `*.example.com`. Links to them from
     notifications and in-app messages open in the app; iOS would otherwise
     open them in Safari, because the app is the one opening them.
     */
    public var universalLinkHosts: [String]
    /**
     The App Group the app shares with its Notification Service Extension
     (`SortmentNotificationService.appGroup`). The notifications the
     extension saw arrive are sent from it as `push_received` when the app
     starts or comes to the foreground. Nil: the `SortmentAppGroup` string
     in the app's Info.plist, if any; without one, no `push_received`.
     */
    public var appGroup: String?
    /// Logs every event and warning (subsystem `com.sortment.sdk`).
    public var debug: Bool

    public init(
        apiHost: String = "https://chat.sortment.com",
        app: AppInfo? = nil,
        flushIntervalSeconds: Double = 10,
        flushAt: Int = 20,
        maxQueueSize: Int = 1000,
        maxRetries: Int = 10,
        autoCapture: AutoCapture = AutoCapture(),
        sessionTimeoutMinutes: Int = 30,
        defaultConsent: ConsentState = .granted,
        maskSensitiveFields: Bool = true,
        sensitiveFields: [String] = [],
        inApp: InAppOptions = InAppOptions(),
        universalLinkHosts: [String] = [],
        appGroup: String? = nil,
        debug: Bool = false
    ) {
        self.apiHost = apiHost
        self.app = app
        self.flushIntervalSeconds = flushIntervalSeconds
        self.flushAt = flushAt
        self.maxQueueSize = maxQueueSize
        self.maxRetries = maxRetries
        self.autoCapture = autoCapture
        self.sessionTimeoutMinutes = sessionTimeoutMinutes
        self.defaultConsent = defaultConsent
        self.maskSensitiveFields = maskSensitiveFields
        self.sensitiveFields = sensitiveFields
        self.inApp = inApp
        self.universalLinkHosts = universalLinkHosts
        self.appGroup = appGroup
        self.debug = debug
    }
}

/// Who sends the device's push notifications.
public enum PushProvider: String {
    /// Apple Push Notification service: the token from `didRegisterForRemoteNotificationsWithDeviceToken`.
    case apns
    /// Firebase Cloud Messaging, when the app uses Firebase for iOS pushes.
    case fcm
}

public struct PushToken: Equatable {
    public let provider: PushProvider
    public let token: String

    public init(provider: PushProvider, token: String) {
        self.provider = provider
        self.token = token
    }
}

public enum InAppMessageType: String {
    case toast, banner, modal
}

public struct InAppCta: Equatable {
    public let label: String
    /// Where the button leads, or nil to just close the message.
    public let url: String?
}

/// One in-app message, ready to render. Text is plain text.
public struct InAppMessage: Equatable {
    public let messageId: String
    public let type: InAppMessageType
    public let placementKey: String
    public let title: String
    public let body: String
    public let imageUrl: String?
    public let ctas: [InAppCta]
    public let url: String?
    public let dismissible: Bool
    /// How many times one user may see it; nil for no limit.
    public let maxImpressions: Int?
    public let campaignUuid: String?
    public let journeyUuid: String?
}

/// What the user did with a message, recorded as an event.
public enum InAppAction {
    case impression, click, dismiss

    var event: String {
        switch self {
        case .impression: return "in_app_impression"
        case .click: return "in_app_click"
        case .dismiss: return "in_app_dismiss"
        }
    }
}
