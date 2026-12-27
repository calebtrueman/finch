// SPDX-License-Identifier: MIT OR Apache-2.0
import Darwin
import Foundation
import Security
import dnssd

public protocol IPAddress: Sendable {
    var rawValue: Data { get }
    var interface: NWInterface? { get }
    var isLoopback: Bool { get }
    var isLinkLocal: Bool { get }
    var isMulticast: Bool { get }
    init?(_ rawValue: Data, _ interface: NWInterface?)
    init?(_ string: String)
}

public struct IPv4Address: IPAddress, Hashable, CustomDebugStringConvertible {
    public static let any = IPv4Address(bytes: [0, 0, 0, 0])
    public static let broadcast = IPv4Address(bytes: [255, 255, 255, 255])
    public static let loopback = IPv4Address(bytes: [127, 0, 0, 1])
    public static let allHostsGroup = IPv4Address(bytes: [224, 0, 0, 1])
    public static let allRoutersGroup = IPv4Address(bytes: [224, 0, 0, 2])
    public static let allReportsGroup = IPv4Address(bytes: [224, 0, 0, 22])
    public static let mdnsGroup = IPv4Address(bytes: [224, 0, 0, 251])

    public let rawValue: Data
    public let interface: NWInterface?

    private init(bytes: [UInt8]) {
        rawValue = Data(bytes)
        interface = nil
    }

    public init?(_ rawValue: Data, _ interface: NWInterface? = nil) {
        guard rawValue.count == 4 else { return nil }
        self.rawValue = rawValue
        self.interface = interface
    }

    /* (as inet_aton reads it: "1.2.3" and "0x7f.1" are addresses too; "%lo0" names an interface) */
    public init?(_ string: String) {
        let (address, interface) = splitScope(string)
        var value = in_addr()
        guard let first = address.utf8.first, (0x30...0x39).contains(first), address.withCString({ inet_aton($0, &value) }) == 1 else { return nil }
        rawValue = withUnsafeBytes(of: value) { Data($0) }
        self.interface = interface
    }

    public var isLoopback: Bool { self == .loopback }
    public var isLinkLocal: Bool { rawValue.count == 4 && rawValue[0] == 169 && rawValue[1] == 254 }
    public var isMulticast: Bool { rawValue.count == 4 && (224...239).contains(rawValue[0]) }

    var addressText: String { addressString(AF_INET, rawValue) ?? rawValue.map(String.init).joined(separator: ".") }
    public var debugDescription: String { addressText + (interface.map { "%" + $0.name } ?? "") }
}

public struct IPv6Address: IPAddress, Hashable, CustomDebugStringConvertible {
    public static let any = IPv6Address(bytes: Array(repeating: 0, count: 16))
    public static let loopback = IPv6Address(bytes: Array(repeating: 0, count: 15) + [1])
    public static let broadcast = IPv6Address(bytes: Array(repeating: 0, count: 16))
    public static let nodeLocalNodes = IPv6Address(bytes: [0xff, 0x01] + Array(repeating: 0, count: 13) + [1])
    public static let linkLocalNodes = IPv6Address(bytes: [0xff, 0x02] + Array(repeating: 0, count: 13) + [1])
    public static let linkLocalRouters = IPv6Address(bytes: [0xff, 0x02] + Array(repeating: 0, count: 13) + [2])

    public enum Scope: UInt8 {
        case nodeLocal = 1
        case linkLocal = 2
        case siteLocal = 5
        case organizationLocal = 8
        case global = 14
    }

    public let rawValue: Data
    public let interface: NWInterface?

    private init(bytes: [UInt8]) {
        rawValue = Data(bytes)
        interface = nil
    }

    public init?(_ rawValue: Data, _ interface: NWInterface? = nil) {
        guard rawValue.count == 16 else { return nil }
        self.rawValue = rawValue
        self.interface = interface
    }

    public init?(_ string: String) {
        let (address, interface) = splitScope(string)
        var value = in6_addr()
        guard address.withCString({ inet_pton(AF_INET6, $0, &value) }) == 1 else { return nil }
        rawValue = withUnsafeBytes(of: value) { Data($0) }
        self.interface = interface
    }

    private var bytes: [UInt8] { Array(rawValue) }
    public var isAny: Bool { bytes.allSatisfy { $0 == 0 } }
    public var isLoopback: Bool { bytes.dropLast().allSatisfy { $0 == 0 } && rawValue.last == 1 }
    /* ("::1.2.3.4"; "::" and "::1" are themselves) */
    public var isIPv4Compatabile: Bool { bytes.prefix(12).allSatisfy { $0 == 0 } && !isAny && !isLoopback }
    public var isIPv4Mapped: Bool { bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff }
    public var asIPv4: IPv4Address? { isIPv4Mapped || isIPv4Compatabile ? IPv4Address(Data(rawValue.suffix(4)), interface) : nil }
    public var is6to4: Bool { bytes[0] == 0x20 && bytes[1] == 0x02 }
    public var multicastScope: Scope? { isMulticast ? Scope(rawValue: bytes[1] & 0x0f) : nil }
    public var isUniqueLocal: Bool { bytes[0] & 0xfe == 0xfc }
    public var isLinkLocal: Bool { rawValue.count == 16 && rawValue[0] == 0xfe && rawValue[1] & 0xc0 == 0x80 }
    public var isMulticast: Bool { rawValue.first == 0xff }

    var addressText: String { addressString(AF_INET6, rawValue) ?? "::" }
    public var debugDescription: String { addressText + (interface.map { "%" + $0.name } ?? "") }
}

/* "fe80::1%lo0": what's before the interface, and the interface if there is one of that name. */
private func splitScope(_ string: String) -> (String, NWInterface?) {
    guard let percent = string.firstIndex(of: "%") else { return (string, nil) }
    let name = String(string[string.index(after: percent)...])
    let index = if_nametoindex(name)
    return (String(string[..<percent]), index == 0 ? nil : interfaceForIndex(index))
}

private func addressString(_ family: Int32, _ data: Data) -> String? {
    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    let ok = data.withUnsafeBytes { bytes -> UnsafePointer<CChar>? in
        guard let base = bytes.baseAddress else { return nil }
        return inet_ntop(family, base, &buffer, socklen_t(buffer.count))
    }
    return ok.map { String(cString: $0) }
}

public enum NWEndpoint: Hashable, CustomDebugStringConvertible, Sendable {
    case hostPort(host: Host, port: Port)
    case service(name: String, type: String, domain: String, interface: NWInterface?)
    case unix(path: String)
    case url(URL)
    case opaque(nw_endpoint_t)

    public enum Host: Hashable, CustomDebugStringConvertible, ExpressibleByStringLiteral, Sendable {
        public typealias StringLiteralType = String

        case name(String, NWInterface?)
        case ipv4(IPv4Address)
        case ipv6(IPv6Address)

        public init(stringLiteral: StringLiteralType) { self.init(stringLiteral) }
        public init(_ string: String) {
            if let address = IPv4Address(string) { self = .ipv4(address) }
            else if let address = IPv6Address(string) { self = .ipv6(address) }
            else {
                let (name, interface) = splitScope(string)
                self = .name(name.isEmpty ? "." : name, interface)
            }
        }

        public var interface: NWInterface? {
            if case let .name(_, interface) = self { return interface }
            if case let .ipv4(address) = self { return address.interface }
            if case let .ipv6(address) = self { return address.interface }
            return nil
        }

        public var debugDescription: String {
            switch self {
            case let .name(name, interface): return name + (interface.map { "%" + $0.name } ?? "")
            case let .ipv4(address): return address.debugDescription
            case let .ipv6(address): return address.debugDescription
            }
        }
    }

    public struct Port: Hashable, CustomDebugStringConvertible, ExpressibleByIntegerLiteral, RawRepresentable, Sendable {
        public typealias IntegerLiteralType = UInt16
        public typealias RawValue = UInt16
        public static let any = Port(uncheckedRawValue: 0)
        public static let ssh = Port(uncheckedRawValue: 22)
        public static let smtp = Port(uncheckedRawValue: 25)
        public static let http = Port(uncheckedRawValue: 80)
        public static let pop = Port(uncheckedRawValue: 110)
        public static let imap = Port(uncheckedRawValue: 143)
        public static let https = Port(uncheckedRawValue: 443)
        public static let imaps = Port(uncheckedRawValue: 993)
        public static let socks = Port(uncheckedRawValue: 1080)

        public let rawValue: UInt16
        private init(uncheckedRawValue: UInt16) { rawValue = uncheckedRawValue }
        public init?(rawValue: UInt16) { self.rawValue = rawValue }
        public init(integerLiteral value: UInt16) { rawValue = value }

        public init?(_ service: String) {
            if let first = service.utf8.first, (0x30...0x39).contains(first) {
                guard let number = UInt16(service) else { return nil }
                rawValue = number
                return
            }
            guard let entry = service.withCString({ getservbyname($0, nil) }) else { return nil }
            rawValue = UInt16(bigEndian: UInt16(truncatingIfNeeded: entry.pointee.s_port))
        }

        public var debugDescription: String { "\(rawValue)" }
    }

    /* An opaque endpoint's own value; another endpoint is itself. */
    var resolved: NWEndpoint {
        guard case let .opaque(object) = self, let endpoint = nwEndpoint(object) else { return self }
        return endpoint.resolved
    }

    public var interface: NWInterface? {
        switch self {
        case let .hostPort(host, _): return host.interface
        case let .service(_, _, _, interface): return interface
        case .unix, .url: return nil
        case .opaque: return resolved.isOpaque ? nil : resolved.interface
        }
    }
    private var isOpaque: Bool {
        if case .opaque = self { return true }
        return false
    }

    public var txtRecord: NWTXTRecord? {
        guard case let .opaque(object) = self else { return nil }
        return (object as AnyObject as? NWConcreteEndpoint)?.txtRecord
    }

    public init?(copying endpoint: NWEndpoint, newPort: NWEndpoint.Port) {
        switch endpoint {
        case let .hostPort(host, _): self = .hostPort(host: host, port: newPort)
        case let .service(_, _, domain, _):
            guard !domain.isEmpty else { return nil }
            self = endpoint
        case .unix: self = .opaque(NWConcreteEndpoint(endpoint))
        case let .url(url):
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
            parts.port = Int(newPort.rawValue)
            guard let url = parts.url else { return nil }
            self = .url(url)
        case .opaque:
            guard !endpoint.resolved.isOpaque, let copy = NWEndpoint(copying: endpoint.resolved, newPort: newPort) else { return nil }
            self = copy
        }
    }

    public static func == (lhs: NWEndpoint, rhs: NWEndpoint) -> Bool {
        switch (lhs, rhs) {
        case let (.hostPort(a, b), .hostPort(c, d)): return a == c && b == d
        case let (.service(a, b, c, d), .service(e, f, g, h)): return a == e && b == f && c == g && d == h
        case let (.unix(a), .unix(b)): return a == b
        case let (.url(a), .url(b)): return a == b
        case let (.opaque(a), .opaque(b)): return a === b || (!lhs.resolved.isOpaque && lhs.resolved == rhs.resolved)
        default: return false
        }
    }
    public func hash(into hasher: inout Hasher) {
        switch self {
        case let .hostPort(host, port):
            hasher.combine(0)
            hasher.combine(host)
            hasher.combine(port)
        case let .service(name, type, domain, interface):
            hasher.combine(1)
            hasher.combine(name)
            hasher.combine(type)
            hasher.combine(domain)
            hasher.combine(interface)
        case let .unix(path):
            hasher.combine(2)
            hasher.combine(path)
        case let .url(url):
            hasher.combine(3)
            hasher.combine(url)
        case .opaque:
            hasher.combine(4)
            if !resolved.isOpaque { hasher.combine(resolved) }
        }
    }

    public var debugDescription: String {
        switch self {
        case let .hostPort(host, port):
            if case .ipv6 = host { return "\(host.debugDescription).\(port.rawValue)" }
            return "\(host.debugDescription):\(port.rawValue)"
        case let .service(name, type, domain, _):
            return Self.escaped(name) + "." + [type, domain].filter { !$0.isEmpty }.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
                .joined(separator: ".") + (domain.isEmpty ? "" : ".")
        case let .unix(path): return path
        case let .url(url): return url.absoluteString
        case .opaque:
            if case let .unix(path) = resolved { return "AF_UNIX:\"\(path)\"" }
            return resolved.isOpaque ? "" : resolved.debugDescription
        }
    }
    /* A service's name as DNS-SD writes it in a full name. */
    private static func escaped(_ name: String) -> String {
        var text = ""
        for scalar in name.unicodeScalars {
            if scalar == "." || scalar == "\\" { text += "\\" + String(scalar) }
            else if scalar.value <= 32 { text += String(format: "\\%03d", scalar.value) }
            else { text.unicodeScalars.append(scalar) }
        }
        return text
    }
}

public enum NWError: Error, Equatable, CustomDebugStringConvertible, Sendable {
    case posix(POSIXErrorCode)
    case dns(DNSServiceErrorType)
    case tls(OSStatus)
    case wifiAware(Int32)

    private var message: String {
        switch self {
        case let .posix(code): return String(cString: strerror(code.rawValue))
        case let .dns(code): return Self.dnsNames[code] ?? "<INVALID ERROR CODE>"
        case let .tls(code): return SecCopyErrorMessageString(code, nil) as String? ?? "OSStatus \(code)"
        case .wifiAware: return "Wi-Fi Aware"
        }
    }

    public var debugDescription: String {
        if case let .posix(code) = self { return "\(code): \(message)" }
        return "\(errorCode): \(message)"
    }

    /* (DNS-SD's error names, from its header) */
    private static let dnsNames: [Int32: String] = [
        0: "NoError", -65537: "Unknown", -65538: "NoSuchName", -65539: "NoMemory", -65540: "BadParam", -65541: "BadReference",
        -65542: "BadState", -65543: "BadFlags", -65544: "Unsupported", -65545: "NotInitialized", -65547: "AlreadyRegistered",
        -65548: "NameConflict", -65549: "Invalid", -65550: "Firewall", -65551: "Incompatible", -65552: "BadInterfaceIndex",
        -65553: "Refused", -65554: "NoSuchRecord", -65555: "NoAuth", -65556: "NoSuchKey", -65557: "NATTraversal",
        -65558: "DoubleNAT", -65559: "BadTime", -65560: "BadSig", -65561: "BadKey", -65562: "Transient",
        -65563: "ServiceNotRunning", -65564: "NATPortMappingUnsupported", -65565: "NATPortMappingDisabled", -65566: "NoRouter",
        -65567: "PollingMode", -65568: "Timeout", -65569: "DefunctConnection", -65570: "PolicyDenied", -65571: "NotPermitted"
    ]
}

extension NWError: CustomNSError {
    public static var errorDomain: String { "Network.NWError" }
    public var errorCode: Int {
        switch self {
        case let .posix(code): return Int(code.rawValue)
        case let .dns(code), let .tls(code), let .wifiAware(code): return Int(code)
        }
    }
    public var errorUserInfo: [String: Any] { ["NSDescription": message] }
    /* (NSError's domain is errorDomain; `_domain` asked for by name is the kind of error) */
    @_implements(Error, _domain)
    public var _bridgedDomain: String { Self.errorDomain }
    public var _domain: String {
        switch self {
        case .posix: return "NSPOSIXErrorDomain"
        case .dns: return "kNWErrorDomainDNS"
        case .tls: return "NSOSStatusErrorDomain"
        case .wifiAware: return "kNWErrorDomainWiFiAware"
        }
    }
}
