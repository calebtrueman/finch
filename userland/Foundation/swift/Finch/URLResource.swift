// SPDX-License-Identifier: MIT OR Apache-2.0
// URLResource (a localized file of a bundle, named but not yet looked up), and the lookups
// of a bundle's strings in given languages.

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
public struct URLResource: Hashable, Codable, Sendable {
    public let bundle: Bundle
    public let name: String
    public let subdirectory: String?
    public var locale: Locale

    public init(name: String, subdirectory: String? = nil, locale: Locale = .current, bundle: Bundle = .main) {
        self.name = name
        self.subdirectory = subdirectory
        self.locale = locale
        self.bundle = bundle
    }

    private enum CodingKeys: String, CodingKey { case bundlePath, name, subdirectory, locale }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bundle.bundlePath, forKey: .bundlePath)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(subdirectory, forKey: .subdirectory)
        try c.encode(locale, forKey: .locale)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .bundlePath)
        guard let bundle = path == Bundle.main.bundlePath ? .main : Bundle(path: path) else {
            throw DecodingError.dataCorruptedError(forKey: .bundlePath, in: c, debugDescription: "No bundle at \(path)")
        }
        self.init(name: try c.decode(String.self, forKey: .name),
                  subdirectory: try c.decodeIfPresent(String.self, forKey: .subdirectory),
                  locale: try c.decode(Locale.self, forKey: .locale), bundle: bundle)
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension URL {
    /// The file, in the bundle's localization closest to the resource's locale.
    public init?(resource: URLResource) {
        guard !resource.name.isEmpty else { return nil }
        let localization = Bundle.preferredLocalizations(from: resource.bundle.localizations,
                                                         forPreferences: [resource.locale.identifier(.bcp47)]).first
        guard let url = resource.bundle.url(forResource: resource.name, withExtension: nil, subdirectory: resource.subdirectory,
                                            localization: localization) else { return nil }
        self = url.absoluteURL
    }
}

extension Bundle {
    @available(macOS 15.4, iOS 18.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *)
    public func localizedString(forKey key: String, value: String?, table tableName: String?,
                                localizations: [Locale.Language]) -> String {
        __localizedString(forKey: key, value: value, table: tableName, localizations: localizations.map { $0.minimalIdentifier })
    }

    /// The bundle of the image that holds an address (Bundle(_dsoHandle:) calls this).
    @available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
    public convenience init?(__dsoHandle handle: UnsafeRawPointer) {
        var info = Dl_info()
        guard dladdr(handle, &info) != 0, let name = info.dli_fname else { return nil }
        let image = URL(fileURLWithPath: String(cString: name)).resolvingSymlinksInPath()
        // The main bundle, or the nearest folder above whose bundle this image is the code of.
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath() == image ? Bundle.main.bundleURL : image
        if folder == image {
            var found = false
            for _ in 0..<4 where !found {
                folder.deleteLastPathComponent()
                found = Bundle(url: folder)?.executableURL?.resolvingSymlinksInPath() == image
            }
            guard found else { return nil }
        }
        self.init(path: folder.path)
    }
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
extension UndoManager {
    /// What setActionName(LocalizedStringResource) compiles into a client calls.
    @usableFromInline @MainActor @preconcurrency
    internal func _setActionNameLocalizedStringResource(_ actionName: LocalizedStringResource?) {
        setActionName(actionName.map { String(AttributedString(localized: $0).characters) } ?? "")
    }
}
