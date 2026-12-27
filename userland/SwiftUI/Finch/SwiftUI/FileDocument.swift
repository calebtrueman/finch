// SPDX-License-Identifier: MIT OR Apache-2.0
//
// FileDocument and ReferenceFileDocument, to Apple's interface: documents as values, and as
// objects saved from snapshots. FileDialogs.swift exports them.

public import Combine
public import Foundation
import SwiftUICore
public import UniformTypeIdentifiers

@available(OpenSwiftUI_v2_0, *)
public struct FileDocumentReadConfiguration {
    public let contentType: UTType
    public let file: FileWrapper
}

@available(OpenSwiftUI_v2_0, *)
public struct FileDocumentWriteConfiguration {
    public let contentType: UTType
    public let existingFile: FileWrapper?
}

@available(*, unavailable) extension FileDocumentReadConfiguration: Sendable {}
@available(*, unavailable) extension FileDocumentWriteConfiguration: Sendable {}

@available(OpenSwiftUI_v2_0, *)
@preconcurrency
public protocol FileDocument: Sendable {
    static var readableContentTypes: [UTType] { get }
    static var writableContentTypes: [UTType] { get }
    init(configuration: Self.ReadConfiguration) throws
    typealias ReadConfiguration = FileDocumentReadConfiguration
    func fileWrapper(configuration: Self.WriteConfiguration) throws -> FileWrapper
    typealias WriteConfiguration = FileDocumentWriteConfiguration
}

@available(OpenSwiftUI_v2_0, *)
extension FileDocument {
    public static var writableContentTypes: [UTType] { readableContentTypes }
}

@available(OpenSwiftUI_v2_0, *)
@preconcurrency
public protocol ReferenceFileDocument: ObservableObject, Sendable {
    associatedtype Snapshot
    static var readableContentTypes: [UTType] { get }
    static var writableContentTypes: [UTType] { get }
    init(configuration: Self.ReadConfiguration) throws
    typealias ReadConfiguration = FileDocumentReadConfiguration
    func snapshot(contentType: UTType) throws -> Self.Snapshot
    func fileWrapper(snapshot: Self.Snapshot, configuration: Self.WriteConfiguration) throws -> FileWrapper
    typealias WriteConfiguration = FileDocumentWriteConfiguration
}

@available(OpenSwiftUI_v2_0, *)
extension ReferenceFileDocument {
    public static var writableContentTypes: [UTType] { readableContentTypes }
}
