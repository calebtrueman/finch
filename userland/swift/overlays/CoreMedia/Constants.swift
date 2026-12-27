// SPDX-License-Identifier: MIT OR Apache-2.0
// CoreMedia's constants under their Swift names: errors, keys, format codes and flags.
import CoreAudioTypes
import CoreVideo
import Foundation

private func error(_ code: OSStatus) -> NSError { NSError(domain: NSOSStatusErrorDomain, code: Int(code)) }

extension CMClock {
    public struct Error: Sendable {
        public static let missingRequiredParameter = error(kCMClockError_MissingRequiredParameter)
        public static let invalidParameter = error(kCMClockError_InvalidParameter)
        public static let allocationFailed = error(kCMClockError_AllocationFailed)
        public static let unsupportedOperation = error(kCMClockError_UnsupportedOperation)
    }
}

extension CMTimebase {
    public struct Error: Sendable {
        public static let missingRequiredParameter = error(kCMTimebaseError_MissingRequiredParameter)
        public static let invalidParameter = error(kCMTimebaseError_InvalidParameter)
        public static let allocationFailed = error(kCMTimebaseError_AllocationFailed)
        public static let timerIntervalTooShort = error(kCMTimebaseError_TimerIntervalTooShort)
        public static let readOnly = error(kCMTimebaseError_ReadOnly)
    }
}

extension CMSync {
    public struct Error: Sendable {
        public static let missingRequiredParameter = error(kCMSyncError_MissingRequiredParameter)
        public static let invalidParameter = error(kCMSyncError_InvalidParameter)
        public static let allocationFailed = error(kCMSyncError_AllocationFailed)
        public static let rateMustBeNonZero = error(kCMSyncError_RateMustBeNonZero)
    }
}

extension CMSimpleQueue {
    public struct Error: Sendable {
        public static let allocationFailed = error(kCMSimpleQueueError_AllocationFailed)
        public static let requiredParameterMissing = error(kCMSimpleQueueError_RequiredParameterMissing)
        public static let parameterOutOfRange = error(kCMSimpleQueueError_ParameterOutOfRange)
        public static let queueIsFull = error(kCMSimpleQueueError_QueueIsFull)
    }
}

extension CMSampleBuffer {
    public struct Error: Sendable {
        public static let allocationFailed = error(kCMSampleBufferError_AllocationFailed)
        public static let requiredParameterMissing = error(kCMSampleBufferError_RequiredParameterMissing)
        public static let alreadyHasDataBuffer = error(kCMSampleBufferError_AlreadyHasDataBuffer)
        public static let bufferNotReady = error(kCMSampleBufferError_BufferNotReady)
        public static let sampleIndexOutOfRange = error(kCMSampleBufferError_SampleIndexOutOfRange)
        public static let bufferHasNoSampleSizes = error(kCMSampleBufferError_BufferHasNoSampleSizes)
        public static let bufferHasNoSampleTimingInfo = error(kCMSampleBufferError_BufferHasNoSampleTimingInfo)
        public static let arrayTooSmall = error(kCMSampleBufferError_ArrayTooSmall)
        public static let invalidEntryCount = error(kCMSampleBufferError_InvalidEntryCount)
        public static let cannotSubdivide = error(kCMSampleBufferError_CannotSubdivide)
        public static let sampleTimingInfoInvalid = error(kCMSampleBufferError_SampleTimingInfoInvalid)
        public static let invalidMediaTypeForOperation = error(kCMSampleBufferError_InvalidMediaTypeForOperation)
        public static let invalidSampleData = error(kCMSampleBufferError_InvalidSampleData)
        public static let invalidMediaFormat = error(kCMSampleBufferError_InvalidMediaFormat)
        public static let invalidated = error(kCMSampleBufferError_Invalidated)
        public static let dataFailed = error(kCMSampleBufferError_DataFailed)
        public static let dataCanceled = error(kCMSampleBufferError_DataCanceled)
    }
}

extension CMBufferQueue {
    public struct Error: Sendable {
        public static let allocationFailed = error(kCMBufferQueueError_AllocationFailed)
        public static let requiredParameterMissing = error(kCMBufferQueueError_RequiredParameterMissing)
        public static let invalidCMBufferCallbacksStruct = error(kCMBufferQueueError_InvalidCMBufferCallbacksStruct)
        public static let enqueueAfterEndOfData = error(kCMBufferQueueError_EnqueueAfterEndOfData)
        public static let queueIsFull = error(kCMBufferQueueError_QueueIsFull)
        public static let badTriggerDuration = error(kCMBufferQueueError_BadTriggerDuration)
        public static let cannotModifyQueueFromTriggerCallback = error(kCMBufferQueueError_CannotModifyQueueFromTriggerCallback)
        public static let invalidTriggerCondition = error(kCMBufferQueueError_InvalidTriggerCondition)
        public static let invalidTriggerToken = error(kCMBufferQueueError_InvalidTriggerToken)
        public static let invalidBuffer = error(kCMBufferQueueError_InvalidBuffer)
    }
}

extension CMFormatDescription {
    public struct Error: Sendable {
        public static let invalidParameter = error(kCMFormatDescriptionError_InvalidParameter)
        public static let allocationFailed = error(kCMFormatDescriptionError_AllocationFailed)
        public static let valueNotAvailable = error(kCMFormatDescriptionError_ValueNotAvailable)
    }
}

extension CMBlockBuffer {
    public struct Error: Sendable {
        public static let structureAllocationFailed = error(kCMBlockBufferStructureAllocationFailedErr)
        public static let blockAllocationFailed = error(kCMBlockBufferBlockAllocationFailedErr)
        public static let badCustomBlockSource = error(kCMBlockBufferBadCustomBlockSourceErr)
        public static let badOffsetParameter = error(kCMBlockBufferBadOffsetParameterErr)
        public static let badLengthParameter = error(kCMBlockBufferBadLengthParameterErr)
        public static let badPointerParameter = error(kCMBlockBufferBadPointerParameterErr)
        public static let emptyBlockBuffer = error(kCMBlockBufferEmptyBBufErr)
        public static let unallocatedBlock = error(kCMBlockBufferUnallocatedBlockErr)
        public static let insufficientSpace = error(kCMBlockBufferInsufficientSpaceErr)
    }
}

