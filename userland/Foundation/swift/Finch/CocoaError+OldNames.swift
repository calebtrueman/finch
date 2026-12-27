// SPDX-License-Identifier: MIT OR Apache-2.0
// The names CocoaError's codes had in Swift 2, which old programs still link to.

@available(macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, *)
extension CocoaError.Code {
    @available(*, deprecated, renamed: "fileNoSuchFile")
    public static var fileNoSuchFileError: CocoaError.Code { .fileNoSuchFile }
    @available(*, deprecated, renamed: "fileLocking")
    public static var fileLockingError: CocoaError.Code { .fileLocking }
    @available(*, deprecated, renamed: "fileReadUnknown")
    public static var fileReadUnknownError: CocoaError.Code { .fileReadUnknown }
    @available(*, deprecated, renamed: "fileReadNoPermission")
    public static var fileReadNoPermissionError: CocoaError.Code { .fileReadNoPermission }
    @available(*, deprecated, renamed: "fileReadInvalidFileName")
    public static var fileReadInvalidFileNameError: CocoaError.Code { .fileReadInvalidFileName }
    @available(*, deprecated, renamed: "fileReadCorruptFile")
    public static var fileReadCorruptFileError: CocoaError.Code { .fileReadCorruptFile }
    @available(*, deprecated, renamed: "fileReadNoSuchFile")
    public static var fileReadNoSuchFileError: CocoaError.Code { .fileReadNoSuchFile }
    @available(*, deprecated, renamed: "fileReadInapplicableStringEncoding")
    public static var fileReadInapplicableStringEncodingError: CocoaError.Code { .fileReadInapplicableStringEncoding }
    @available(*, deprecated, renamed: "fileReadUnsupportedScheme")
    public static var fileReadUnsupportedSchemeError: CocoaError.Code { .fileReadUnsupportedScheme }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileReadTooLarge")
    public static var fileReadTooLargeError: CocoaError.Code { .fileReadTooLarge }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileReadUnknownStringEncoding")
    public static var fileReadUnknownStringEncodingError: CocoaError.Code { .fileReadUnknownStringEncoding }
    @available(*, deprecated, renamed: "fileWriteUnknown")
    public static var fileWriteUnknownError: CocoaError.Code { .fileWriteUnknown }
    @available(*, deprecated, renamed: "fileWriteNoPermission")
    public static var fileWriteNoPermissionError: CocoaError.Code { .fileWriteNoPermission }
    @available(*, deprecated, renamed: "fileWriteInvalidFileName")
    public static var fileWriteInvalidFileNameError: CocoaError.Code { .fileWriteInvalidFileName }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileWriteFileExists")
    public static var fileWriteFileExistsError: CocoaError.Code { .fileWriteFileExists }
    @available(*, deprecated, renamed: "fileWriteInapplicableStringEncoding")
    public static var fileWriteInapplicableStringEncodingError: CocoaError.Code { .fileWriteInapplicableStringEncoding }
    @available(*, deprecated, renamed: "fileWriteUnsupportedScheme")
    public static var fileWriteUnsupportedSchemeError: CocoaError.Code { .fileWriteUnsupportedScheme }
    @available(*, deprecated, renamed: "fileWriteOutOfSpace")
    public static var fileWriteOutOfSpaceError: CocoaError.Code { .fileWriteOutOfSpace }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileWriteVolumeReadOnly")
    public static var fileWriteVolumeReadOnlyError: CocoaError.Code { .fileWriteVolumeReadOnly }
    @available(macOS 10.11, *)
    @available(iOS, unavailable)
    @available(*, deprecated, renamed: "fileManagerUnmountUnknown")
    public static var fileManagerUnmountUnknownError: CocoaError.Code { .fileManagerUnmountUnknown }
    @available(macOS 10.11, *)
    @available(iOS, unavailable)
    @available(*, deprecated, renamed: "fileManagerUnmountBusy")
    public static var fileManagerUnmountBusyError: CocoaError.Code { .fileManagerUnmountBusy }
    @available(*, deprecated, renamed: "keyValueValidation")
    public static var keyValueValidationError: CocoaError.Code { .keyValueValidation }
    @available(*, deprecated, renamed: "formatting")
    public static var formattingError: CocoaError.Code { .formatting }
    @available(*, deprecated, renamed: "userCancelled")
    public static var userCancelledError: CocoaError.Code { .userCancelled }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "featureUnsupported")
    public static var featureUnsupportedError: CocoaError.Code { .featureUnsupported }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableNotLoadable")
    public static var executableNotLoadableError: CocoaError.Code { .executableNotLoadable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableArchitectureMismatch")
    public static var executableArchitectureMismatchError: CocoaError.Code { .executableArchitectureMismatch }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableRuntimeMismatch")
    public static var executableRuntimeMismatchError: CocoaError.Code { .executableRuntimeMismatch }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableLoad")
    public static var executableLoadError: CocoaError.Code { .executableLoad }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableLink")
    public static var executableLinkError: CocoaError.Code { .executableLink }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadCorrupt")
    public static var propertyListReadCorruptError: CocoaError.Code { .propertyListReadCorrupt }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadUnknownVersion")
    public static var propertyListReadUnknownVersionError: CocoaError.Code { .propertyListReadUnknownVersion }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadStream")
    public static var propertyListReadStreamError: CocoaError.Code { .propertyListReadStream }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListWriteStream")
    public static var propertyListWriteStreamError: CocoaError.Code { .propertyListWriteStream }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListWriteInvalid")
    public static var propertyListWriteInvalidError: CocoaError.Code { .propertyListWriteInvalid }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "ubiquitousFileUnavailable")
    public static var ubiquitousFileUnavailableError: CocoaError.Code { .ubiquitousFileUnavailable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "ubiquitousFileNotUploadedDueToQuota")
    public static var ubiquitousFileNotUploadedDueToQuotaError: CocoaError.Code { .ubiquitousFileNotUploadedDueToQuota }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityHandoffFailed")
    public static var userActivityHandoffFailedError: CocoaError.Code { .userActivityHandoffFailed }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityConnectionUnavailable")
    public static var userActivityConnectionUnavailableError: CocoaError.Code { .userActivityConnectionUnavailable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityRemoteApplicationTimedOut")
    public static var userActivityRemoteApplicationTimedOutError: CocoaError.Code { .userActivityRemoteApplicationTimedOut }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityHandoffUserInfoTooLarge")
    public static var userActivityHandoffUserInfoTooLargeError: CocoaError.Code { .userActivityHandoffUserInfoTooLarge }
    @available(macOS 10.11, iOS 9.0, *)
    @available(*, deprecated, renamed: "coderReadCorrupt")
    public static var coderReadCorruptError: CocoaError.Code { .coderReadCorrupt }
    @available(macOS 10.11, iOS 9.0, *)
    @available(*, deprecated, renamed: "coderValueNotFound")
    public static var coderValueNotFoundError: CocoaError.Code { .coderValueNotFound }
}

@available(macOS 10.10, iOS 8.0, watchOS 2.0, tvOS 9.0, *)
extension CocoaError {
    @available(*, deprecated, renamed: "fileNoSuchFile")
    public static var fileNoSuchFileError: CocoaError.Code { .fileNoSuchFile }
    @available(*, deprecated, renamed: "fileLocking")
    public static var fileLockingError: CocoaError.Code { .fileLocking }
    @available(*, deprecated, renamed: "fileReadUnknown")
    public static var fileReadUnknownError: CocoaError.Code { .fileReadUnknown }
    @available(*, deprecated, renamed: "fileReadNoPermission")
    public static var fileReadNoPermissionError: CocoaError.Code { .fileReadNoPermission }
    @available(*, deprecated, renamed: "fileReadInvalidFileName")
    public static var fileReadInvalidFileNameError: CocoaError.Code { .fileReadInvalidFileName }
    @available(*, deprecated, renamed: "fileReadCorruptFile")
    public static var fileReadCorruptFileError: CocoaError.Code { .fileReadCorruptFile }
    @available(*, deprecated, renamed: "fileReadNoSuchFile")
    public static var fileReadNoSuchFileError: CocoaError.Code { .fileReadNoSuchFile }
    @available(*, deprecated, renamed: "fileReadInapplicableStringEncoding")
    public static var fileReadInapplicableStringEncodingError: CocoaError.Code { .fileReadInapplicableStringEncoding }
    @available(*, deprecated, renamed: "fileReadUnsupportedScheme")
    public static var fileReadUnsupportedSchemeError: CocoaError.Code { .fileReadUnsupportedScheme }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileReadTooLarge")
    public static var fileReadTooLargeError: CocoaError.Code { .fileReadTooLarge }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileReadUnknownStringEncoding")
    public static var fileReadUnknownStringEncodingError: CocoaError.Code { .fileReadUnknownStringEncoding }
    @available(*, deprecated, renamed: "fileWriteUnknown")
    public static var fileWriteUnknownError: CocoaError.Code { .fileWriteUnknown }
    @available(*, deprecated, renamed: "fileWriteNoPermission")
    public static var fileWriteNoPermissionError: CocoaError.Code { .fileWriteNoPermission }
    @available(*, deprecated, renamed: "fileWriteInvalidFileName")
    public static var fileWriteInvalidFileNameError: CocoaError.Code { .fileWriteInvalidFileName }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileWriteFileExists")
    public static var fileWriteFileExistsError: CocoaError.Code { .fileWriteFileExists }
    @available(*, deprecated, renamed: "fileWriteInapplicableStringEncoding")
    public static var fileWriteInapplicableStringEncodingError: CocoaError.Code { .fileWriteInapplicableStringEncoding }
    @available(*, deprecated, renamed: "fileWriteUnsupportedScheme")
    public static var fileWriteUnsupportedSchemeError: CocoaError.Code { .fileWriteUnsupportedScheme }
    @available(*, deprecated, renamed: "fileWriteOutOfSpace")
    public static var fileWriteOutOfSpaceError: CocoaError.Code { .fileWriteOutOfSpace }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "fileWriteVolumeReadOnly")
    public static var fileWriteVolumeReadOnlyError: CocoaError.Code { .fileWriteVolumeReadOnly }
    @available(macOS 10.11, *)
    @available(iOS, unavailable)
    @available(*, deprecated, renamed: "fileManagerUnmountUnknown")
    public static var fileManagerUnmountUnknownError: CocoaError.Code { .fileManagerUnmountUnknown }
    @available(macOS 10.11, *)
    @available(iOS, unavailable)
    @available(*, deprecated, renamed: "fileManagerUnmountBusy")
    public static var fileManagerUnmountBusyError: CocoaError.Code { .fileManagerUnmountBusy }
    @available(*, deprecated, renamed: "keyValueValidation")
    public static var keyValueValidationError: CocoaError.Code { .keyValueValidation }
    @available(*, deprecated, renamed: "formatting")
    public static var formattingError: CocoaError.Code { .formatting }
    @available(*, deprecated, renamed: "userCancelled")
    public static var userCancelledError: CocoaError.Code { .userCancelled }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "featureUnsupported")
    public static var featureUnsupportedError: CocoaError.Code { .featureUnsupported }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableNotLoadable")
    public static var executableNotLoadableError: CocoaError.Code { .executableNotLoadable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableArchitectureMismatch")
    public static var executableArchitectureMismatchError: CocoaError.Code { .executableArchitectureMismatch }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableRuntimeMismatch")
    public static var executableRuntimeMismatchError: CocoaError.Code { .executableRuntimeMismatch }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableLoad")
    public static var executableLoadError: CocoaError.Code { .executableLoad }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "executableLink")
    public static var executableLinkError: CocoaError.Code { .executableLink }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadCorrupt")
    public static var propertyListReadCorruptError: CocoaError.Code { .propertyListReadCorrupt }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadUnknownVersion")
    public static var propertyListReadUnknownVersionError: CocoaError.Code { .propertyListReadUnknownVersion }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListReadStream")
    public static var propertyListReadStreamError: CocoaError.Code { .propertyListReadStream }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListWriteStream")
    public static var propertyListWriteStreamError: CocoaError.Code { .propertyListWriteStream }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "propertyListWriteInvalid")
    public static var propertyListWriteInvalidError: CocoaError.Code { .propertyListWriteInvalid }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "ubiquitousFileUnavailable")
    public static var ubiquitousFileUnavailableError: CocoaError.Code { .ubiquitousFileUnavailable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "ubiquitousFileNotUploadedDueToQuota")
    public static var ubiquitousFileNotUploadedDueToQuotaError: CocoaError.Code { .ubiquitousFileNotUploadedDueToQuota }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityHandoffFailed")
    public static var userActivityHandoffFailedError: CocoaError.Code { .userActivityHandoffFailed }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityConnectionUnavailable")
    public static var userActivityConnectionUnavailableError: CocoaError.Code { .userActivityConnectionUnavailable }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityRemoteApplicationTimedOut")
    public static var userActivityRemoteApplicationTimedOutError: CocoaError.Code { .userActivityRemoteApplicationTimedOut }
    @available(macOS 10.10, iOS 8.0, *)
    @available(*, deprecated, renamed: "userActivityHandoffUserInfoTooLarge")
    public static var userActivityHandoffUserInfoTooLargeError: CocoaError.Code { .userActivityHandoffUserInfoTooLarge }
    @available(macOS 10.11, iOS 9.0, *)
    @available(*, deprecated, renamed: "coderReadCorrupt")
    public static var coderReadCorruptError: CocoaError.Code { .coderReadCorrupt }
    @available(macOS 10.11, iOS 9.0, *)
    @available(*, deprecated, renamed: "coderValueNotFound")
    public static var coderValueNotFoundError: CocoaError.Code { .coderValueNotFound }
}
