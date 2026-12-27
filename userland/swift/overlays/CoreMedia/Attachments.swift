// SPDX-License-Identifier: MIT OR Apache-2.0
// Attachments on block, sample and CoreVideo buffers.
import CoreVideo
import Foundation

public protocol CMAttachmentBearerProtocol {
    var attachments: CMAttachmentBearerAttachments { get }
    func propagateAttachments<T: CMAttachmentBearerProtocol>(to destination: T)
}

/// A buffer's attachments. Changes go to the buffer itself.
public struct CMAttachmentBearerAttachments {
    public enum Value {
        case shouldNotPropagate(Any)
        case shouldPropagate(Any)

        public var value: Any {
            switch self {
            case .shouldNotPropagate(let value), .shouldPropagate(let value): return value
            }
        }

        public var mode: Mode {
            switch self {
            case .shouldNotPropagate: return .shouldNotPropagate
            case .shouldPropagate: return .shouldPropagate
            }
        }
    }

    public enum Mode: CMAttachmentMode, Sendable {
        case shouldNotPropagate
        case shouldPropagate

        public init?(rawValue: CMAttachmentMode) {
            switch rawValue {
            case kCMAttachmentMode_ShouldNotPropagate: self = .shouldNotPropagate
            case kCMAttachmentMode_ShouldPropagate: self = .shouldPropagate
            default: return nil
            }
        }

        public var rawValue: CMAttachmentMode {
            self == .shouldPropagate ? kCMAttachmentMode_ShouldPropagate : kCMAttachmentMode_ShouldNotPropagate
        }

        public static func == (a: Mode, b: Mode) -> Bool {
            switch (a, b) {
            case (.shouldPropagate, .shouldPropagate), (.shouldNotPropagate, .shouldNotPropagate): return true
            default: return false
            }
        }
    }

    let bearer: CMAttachmentBearer

    init(_ bearer: CMAttachmentBearer) { self.bearer = bearer }

    public subscript(key: String) -> Value? {
        get {
            var mode = kCMAttachmentMode_ShouldNotPropagate
            guard let value = CMGetAttachment(bearer, key: key as CFString, attachmentModeOut: &mode) else { return nil }
            return mode == kCMAttachmentMode_ShouldPropagate ? .shouldPropagate(value) : .shouldNotPropagate(value)
        }
        set(newValue) {
            guard let newValue else { return CMRemoveAttachment(bearer, key: key as CFString) }
            CMSetAttachment(bearer, key: key as CFString, value: newValue.value as AnyObject, attachmentMode: newValue.mode.rawValue)
        }
    }

    public subscript(key: CMSampleBuffer.AttachmentKey) -> Value? {
        get { self[key.rawValue as String] }
        set { self[key.rawValue as String] = newValue }
    }

    public func removeAll() { CMRemoveAllAttachments(bearer) }

    private func all(_ mode: Mode) -> [String: Any] {
        CMCopyDictionaryOfAttachments(allocator: nil, target: bearer, attachmentMode: mode.rawValue) as? [String: Any] ?? [:]
    }

    public var nonPropagated: [String: Any] { all(.shouldNotPropagate) }
    public var propagated: [String: Any] { all(.shouldPropagate) }

    public func merge(_ attachments: [String: Any], mode: Mode) {
        CMSetAttachments(bearer, attachments: attachments as CFDictionary, attachmentMode: mode.rawValue)
    }
}

@available(*, unavailable)
extension CMAttachmentBearerAttachments: Sendable {}
@available(*, unavailable)
extension CMAttachmentBearerAttachments.Value: Sendable {}

private func propagate(_ source: CMAttachmentBearer, _ destination: some CMAttachmentBearerProtocol) {
    CMPropagateAttachments(source, destination: destination.attachments.bearer)
}

extension CMBlockBuffer: CMAttachmentBearerProtocol {
    public var attachments: CMAttachmentBearerAttachments {
        get { CMAttachmentBearerAttachments(self) }
        _modify {
            var attachments = CMAttachmentBearerAttachments(self)
            yield &attachments
        }
    }

    public func propagateAttachments<T: CMAttachmentBearerProtocol>(to destination: T) { propagate(self, destination) }
}

extension CMSampleBuffer: CMAttachmentBearerProtocol {
    public var attachments: CMAttachmentBearerAttachments {
        get { CMAttachmentBearerAttachments(self) }
        _modify {
            var attachments = CMAttachmentBearerAttachments(self)
            yield &attachments
        }
    }

    public func propagateAttachments<T: CMAttachmentBearerProtocol>(to destination: T) { propagate(self, destination) }
}

extension CVBuffer: CMAttachmentBearerProtocol {
    public var attachments: CMAttachmentBearerAttachments {
        get { CMAttachmentBearerAttachments(self) }
        _modify {
            var attachments = CMAttachmentBearerAttachments(self)
            yield &attachments
        }
    }

    public func propagateAttachments<T: CMAttachmentBearerProtocol>(to destination: T) { propagate(self, destination) }
}
