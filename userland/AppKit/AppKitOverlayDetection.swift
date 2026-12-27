// SPDX-License-Identifier: MIT OR Apache-2.0
// Finch: what pasteboards detect in their contents, in Swift, over the Objective-C methods
// (NSPasteboard.m). Key paths name the patterns, as in Apple's; asking for any other is a
// mistake in the program.

@_exported import AppKit
import DataDetection
import Foundation
import UniformTypeIdentifiers

@available(macOS 15.4, *)
extension NSPasteboard {
  public struct DetectedValues {
    fileprivate var storage: [__NSPasteboardDetectionPattern: Any]

    /// The patterns that were found.
    public var patterns: Set<PartialKeyPath<DetectedValues>> { Self.keyPaths(storage.keys) }

    public var probableWebURL: String { storage[Self.webURL] as? String ?? "" }
    public var probableWebSearch: String { storage[Self.webSearch] as? String ?? "" }
    public var number: Double? { storage[Self.numeric] as? Double }
    public var links: [DDMatchLink] { storage[Self.link] as? [DDMatchLink] ?? [] }
    public var phoneNumbers: [DDMatchPhoneNumber] { storage[Self.phoneNumber] as? [DDMatchPhoneNumber] ?? [] }
    public var emailAddresses: [DDMatchEmailAddress] { storage[Self.emailAddress] as? [DDMatchEmailAddress] ?? [] }
    public var postalAddresses: [DDMatchPostalAddress] { storage[Self.postalAddress] as? [DDMatchPostalAddress] ?? [] }
    public var calendarEvents: [DDMatchCalendarEvent] { storage[Self.calendarEvent] as? [DDMatchCalendarEvent] ?? [] }
    public var shipmentTrackingNumbers: [DDMatchShipmentTrackingNumber] { storage[Self.shipmentTrackingNumber] as? [DDMatchShipmentTrackingNumber] ?? [] }
    public var flightNumbers: [DDMatchFlightNumber] { storage[Self.flightNumber] as? [DDMatchFlightNumber] ?? [] }
    public var moneyAmounts: [DDMatchMoneyAmount] { storage[Self.moneyAmount] as? [DDMatchMoneyAmount] ?? [] }

    private static let webURL = __NSPasteboardDetectionPattern.__probableWebURL
    private static let webSearch = __NSPasteboardDetectionPattern.__probableWebSearch
    private static let numeric = __NSPasteboardDetectionPattern.__number
    private static let link = __NSPasteboardDetectionPattern.__link
    private static let phoneNumber = __NSPasteboardDetectionPattern.__phoneNumber
    private static let emailAddress = __NSPasteboardDetectionPattern.__emailAddress
    private static let postalAddress = __NSPasteboardDetectionPattern.__postalAddress
    private static let calendarEvent = __NSPasteboardDetectionPattern.__calendarEvent
    private static let shipmentTrackingNumber = __NSPasteboardDetectionPattern.__shipmentTrackingNumber
    private static let flightNumber = __NSPasteboardDetectionPattern.__flightNumber
    private static let moneyAmount = __NSPasteboardDetectionPattern.__moneyAmount

    private static let names: [(PartialKeyPath<DetectedValues>, __NSPasteboardDetectionPattern)] = [
      (\.probableWebURL, webURL), (\.probableWebSearch, webSearch), (\.number, numeric),
      (\.links, link),
      (\.phoneNumbers, phoneNumber),
      (\.emailAddresses, emailAddress),
      (\.postalAddresses, postalAddress),
      (\.calendarEvents, calendarEvent),
      (\.shipmentTrackingNumbers, shipmentTrackingNumber),
      (\.flightNumbers, flightNumber),
      (\.moneyAmounts, moneyAmount),
    ]

    fileprivate static func keyPaths(_ patterns: some Sequence<__NSPasteboardDetectionPattern>) -> Set<PartialKeyPath<DetectedValues>> {
      Set(patterns.compactMap { pattern in names.first { $0.1 == pattern }?.0 })
    }

    fileprivate static func patterns(_ keyPaths: Set<PartialKeyPath<DetectedValues>>) -> Set<__NSPasteboardDetectionPattern> {
      Set(keyPaths.map { keyPath in
        guard let name = names.first(where: { $0.0 == keyPath }) else { fatalError("key path unsupported") }
        return name.1
      })
    }
  }

  public struct DetectedMetadata {
    fileprivate var storage: [__NSPasteboardMetadataType: Any]

    public var metadataTypes: Set<PartialKeyPath<DetectedMetadata>> { storage[Self.content] == nil ? [] : [\.contentType] }
    public var contentType: UTType? { storage[Self.content] as? UTType }

    private static let content = __NSPasteboardMetadataType.__contentType

    fileprivate static func types(_ keyPaths: Set<PartialKeyPath<DetectedMetadata>>) -> Set<__NSPasteboardMetadataType> {
      Set(keyPaths.map { keyPath in
        guard keyPath == \.contentType else { fatalError("key path unsupported") }
        return content
      })
    }
  }

  public func detectedPatterns(for keyPaths: Set<PartialKeyPath<NSPasteboard.DetectedValues>>) async throws -> Set<PartialKeyPath<NSPasteboard.DetectedValues>> {
    let patterns = NSPasteboard.DetectedValues.patterns(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectPatterns(forPatterns: patterns) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(NSPasteboard.DetectedValues.keyPaths(found ?? [])))
      }
    }
  }

  public func detectedValues(for keyPaths: Set<PartialKeyPath<NSPasteboard.DetectedValues>>) async throws -> NSPasteboard.DetectedValues {
    let patterns = NSPasteboard.DetectedValues.patterns(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectValues(forPatterns: patterns) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(.init(storage: found ?? [:])))
      }
    }
  }

  public func detectedMetadata(for keyPaths: Set<PartialKeyPath<NSPasteboard.DetectedMetadata>>) async throws -> NSPasteboard.DetectedMetadata {
    let types = NSPasteboard.DetectedMetadata.types(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectMetadata(forTypes: types) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(.init(storage: found ?? [:])))
      }
    }
  }
}

@available(macOS 15.4, *)
extension NSPasteboardItem {
  public typealias DetectedValues = NSPasteboard.DetectedValues
  public typealias DetectedMetadata = NSPasteboard.DetectedMetadata

  public func detectedPatterns(for keyPaths: Set<PartialKeyPath<NSPasteboardItem.DetectedValues>>) async throws -> Set<PartialKeyPath<NSPasteboardItem.DetectedValues>> {
    let patterns = NSPasteboard.DetectedValues.patterns(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectPatterns(forPatterns: patterns) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(NSPasteboard.DetectedValues.keyPaths(found ?? [])))
      }
    }
  }

  public func detectedValues(for keyPaths: Set<PartialKeyPath<NSPasteboardItem.DetectedValues>>) async throws -> NSPasteboardItem.DetectedValues {
    let patterns = NSPasteboard.DetectedValues.patterns(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectValues(forPatterns: patterns) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(.init(storage: found ?? [:])))
      }
    }
  }

  public func detectedMetadata(for keyPaths: Set<PartialKeyPath<NSPasteboardItem.DetectedMetadata>>) async throws -> NSPasteboardItem.DetectedMetadata {
    let types = NSPasteboard.DetectedMetadata.types(keyPaths)
    return try await withCheckedThrowingContinuation { continuation in
      __detectMetadata(forTypes: types) { found, error in
        continuation.resume(with: error.map { .failure($0) } ?? .success(.init(storage: found ?? [:])))
      }
    }
  }
}
