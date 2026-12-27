// SPDX-License-Identifier: MIT OR Apache-2.0
// DataDetection's Swift API: text.dataDetectorMatches(...) and the matches it gives. The
// matches come from NSDataDetector through DDMatch (DDMatch.m), so they are links, email
// addresses and phone numbers; the other kinds have their types here but are never found.
// The kinds Apple keeps private (invitations, sign-in codes, people's identity numbers)
// aren't here.
//
// Built by userland/DataDetection/build.sh.
@_exported import DataDetection
import Foundation

@available(iOS 26.0, macOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *)
public enum DataDetector {
    public struct MatchType: OptionSet, Sendable {
        public let rawValue: UInt64
        public init(rawValue: UInt64) { self.rawValue = rawValue }

        public static let link = MatchType(rawValue: 1 << 1)
        public static let emailAddress = MatchType(rawValue: 1 << 9)
        public static let phoneNumber = MatchType(rawValue: 1 << 0)
        public static let postalAddress = MatchType(rawValue: 1 << 2)
        public static let calendarEvent = MatchType(rawValue: 1 << 3)
        public static let moneyAmount = MatchType(rawValue: 1 << 7)
        public static let measurement = MatchType(rawValue: 1 << 8)
        public static let flightNumber = MatchType(rawValue: 1 << 5)
        public static let shipmentTrackingNumber = MatchType(rawValue: 1 << 4)
        public static let paymentIdentifier = MatchType(rawValue: 1 << 11)
        public static let all: MatchType = [
            .link, .emailAddress, .phoneNumber, .postalAddress, .calendarEvent, .moneyAmount, .measurement, .flightNumber,
            .shipmentTrackingNumber, .paymentIdentifier,
        ]
    }

    /// What is known about where the text came from. Only dates, addresses and money depend on
    /// it, which Finch doesn't find yet.
    public struct Options: Sendable {
        public init() {}
        public var documentDate: Date?
        public var documentTimeZone: TimeZone?
        public var documentLanguageCode: Locale.LanguageCode?
        public var documentRegion: Locale.Region?
    }

    public struct Match: Sendable {
        public enum HighlightStyle: Sendable {
            case hidden
            case url
            case regular
        }

        public enum SemanticDetails: Sendable {
            public struct Link: Sendable {
                public let url: URL
            }
            case link(Link)

            public struct EmailAddress: Sendable {
                public let emailAddress: String
                public let label: String?
            }
            case emailAddress(EmailAddress)

            public struct PhoneNumber: Sendable {
                public let phoneNumber: String
                public let label: String?
            }
            case phoneNumber(PhoneNumber)

            public struct PostalAddress: Sendable {
                public let fullAddress: String
                public let street: String?
                public let city: String?
                public let state: String?
                public let postalCode: String?
                public let region: String?
                public let regionCode: Locale.Region?
                public let label: String?
            }
            case postalAddress(PostalAddress)

            public struct CalendarEvent: Sendable {
                public let allDay: Bool
                public let startDate: Date?
                public let startTimeZone: TimeZone?
                public let endDate: Date?
                public let endTimeZone: TimeZone?
            }
            case calendarEvent(CalendarEvent)

            public struct MoneyAmount: Sendable {
                public let currency: Locale.Currency
                public let amount: Decimal
            }
            case moneyAmount(MoneyAmount)

            public struct FlightNumber: Sendable {
                public let airlineCode: String
                public let flightNumber: Int
            }
            case flightNumber(FlightNumber)

            public struct ShipmentTrackingNumber: Sendable {
                public let carrier: String
                public let trackingNumber: String
                public let trackingURL: URL?
            }
            case shipmentTrackingNumber(ShipmentTrackingNumber)

            public struct Measurement: @unchecked Sendable {
                public let value: Double
                public let possibleDimensions: [Dimension]
                /// The value as a measurement in a unit, without converting it.
                public func measurement<D: Dimension>(in dimension: D) -> Foundation.Measurement<D> {
                    Foundation.Measurement(value: value, unit: dimension)
                }
            }
            case measurement(Measurement)

            public struct PaymentIdentifier: Sendable {
                public enum PaymentSystem: Sendable {
                    case unifiedPaymentsInterface
                }
                public let identifier: String
                public let type: PaymentSystem
            }
            case paymentIdentifier(PaymentIdentifier)
        }

        /// Where the match is, in UTF-16 units.
        @_spi(DataDetection) public let originalRange: NSRange
        /// Where it is in the text. For a substring this counts from the substring's start,
        /// as Apple's does.
        public let range: Range<String.Index>?
        public let preferredHighlightStyle: HighlightStyle
        public let details: SemanticDetails

        /// Nil when the types don't include the match's. Links without email addresses take
        /// those as "mailto:" links.
        fileprivate init?(_ match: DDMatch, in text: String, types: MatchType) {
            switch match {
            case let m as DDMatchLink:
                details = .link(.init(url: m.url))
            case let m as DDMatchEmailAddress:
                if !types.contains(.emailAddress), let url = URL(string: "mailto:" + m.emailAddress) {
                    details = .link(.init(url: url))
                } else {
                    details = .emailAddress(.init(emailAddress: m.emailAddress, label: m.label))
                }
            case let m as DDMatchPhoneNumber:
                details = .phoneNumber(.init(phoneNumber: m.phoneNumber, label: m.label))
            default:
                return nil
            }
            originalRange = (match.value(forKey: "matchedRange") as? NSValue)?.rangeValue ?? NSRange(location: NSNotFound, length: 0)
            range = Range(originalRange, in: text)
            preferredHighlightStyle = .url
            guard types.contains(type) else { return nil }
        }

        fileprivate var type: MatchType {
            switch details {
            case .link: return .link
            case .emailAddress: return .emailAddress
            case .phoneNumber: return .phoneNumber
            case .postalAddress: return .postalAddress
            case .calendarEvent: return .calendarEvent
            case .moneyAmount: return .moneyAmount
            case .flightNumber: return .flightNumber
            case .shipmentTrackingNumber: return .shipmentTrackingNumber
            case .measurement: return .measurement
            case .paymentIdentifier: return .paymentIdentifier
            }
        }
    }
}

extension StringProtocol {
    @available(iOS 26.0, macOS 26.0, watchOS 26.0, tvOS 26.0, visionOS 26.0, *)
    public func dataDetectorMatches(
        _ types: DataDetector.MatchType = .all, options: DataDetector.Options = DataDetector.Options()
    ) -> some AsyncSequence<DataDetector.Match, Never> {
        let text = String(self)
        return AsyncStream<DataDetector.Match> { continuation in
            let search = Task.detached {
                let found = DDMatch.perform(NSSelectorFromString("_finchMatchesInString:"), with: text)?
                    .takeUnretainedValue() as? [DDMatch] ?? []
                for match in found.compactMap({ DataDetector.Match($0, in: text, types: types) }) {
                    continuation.yield(match)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in search.cancel() }
        }
    }
}
