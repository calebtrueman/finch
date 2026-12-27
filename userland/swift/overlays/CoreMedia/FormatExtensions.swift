// SPDX-License-Identifier: MIT OR Apache-2.0
// Format description extensions: their keys, and the values made for them.
import CoreGraphics
import Foundation
import simd

private func dictionary(_ entries: [CFString: Any?]) -> CMFormatDescription.Extensions.Value {
    .init(entries.compactMapValues { $0 } as CFDictionary)
}

private func number<T: Numeric>(_ value: T) -> NSNumber { value as! NSNumber }

extension CMFormatDescription {
    /// The extensions of a format description, by name. Any property list can be a value.
    public struct Extensions: @unchecked Sendable {
        var base: [CFString: CFPropertyList]

        public init() { base = [:] }
        public init(base: [CFString: CFPropertyList]?) { self.base = base ?? [:] }

        init(dictionary: CFDictionary?) { base = (dictionary as? [CFString: AnyObject]) ?? [:] }
        var dictionary: CFDictionary { base as CFDictionary }

        public subscript(key: Key) -> Value? {
            get { base[key.rawValue].map(Value.init) }
            set { base[key.rawValue] = newValue?.propertyListRepresentation }
        }

        public subscript(key: CFString) -> CFPropertyList? {
            get { base[key] }
            set { base[key] = newValue }
        }

        public struct Key: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
            public typealias RawValue = CFString
            public typealias _ObjectiveCType = CFString
            public var rawValue: CFString
            public init(rawValue: CFString) { self.rawValue = rawValue }

            public static let originalCompressionSettings = Self(rawValue: kCMFormatDescriptionExtension_OriginalCompressionSettings)
            public static let sampleDescriptionExtensionAtoms = Self(rawValue: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            public static let verbatimSampleDescription = Self(rawValue: kCMFormatDescriptionExtension_VerbatimSampleDescription)
            public static let verbatimISOSampleEntry = Self(rawValue: kCMFormatDescriptionExtension_VerbatimISOSampleEntry)
            public static let formatName = Self(rawValue: kCMFormatDescriptionExtension_FormatName)
            public static let depth = Self(rawValue: kCMFormatDescriptionExtension_Depth)
            public static let cleanAperture = Self(rawValue: kCMFormatDescriptionExtension_CleanAperture)
            public static let fieldCount = Self(rawValue: kCMFormatDescriptionExtension_FieldCount)
            public static let fieldDetail = Self(rawValue: kCMFormatDescriptionExtension_FieldDetail)
            public static let pixelAspectRatio = Self(rawValue: kCMFormatDescriptionExtension_PixelAspectRatio)
            public static let colorPrimaries = Self(rawValue: kCMFormatDescriptionExtension_ColorPrimaries)
            public static let transferFunction = Self(rawValue: kCMFormatDescriptionExtension_TransferFunction)
            public static let gammaLevel = Self(rawValue: kCMFormatDescriptionExtension_GammaLevel)
            public static let yCbCrMatrix = Self(rawValue: kCMFormatDescriptionExtension_YCbCrMatrix)
            public static let fullRangeVideo = Self(rawValue: kCMFormatDescriptionExtension_FullRangeVideo)
            public static let iccProfile = Self(rawValue: kCMFormatDescriptionExtension_ICCProfile)
            public static let bytesPerRow = Self(rawValue: kCMFormatDescriptionExtension_BytesPerRow)
            public static let chromaLocationTopField = Self(rawValue: kCMFormatDescriptionExtension_ChromaLocationTopField)
            public static let chromaLocationBottomField = Self(rawValue: kCMFormatDescriptionExtension_ChromaLocationBottomField)
            public static let conformsToMPEG2VideoProfile = Self(rawValue: kCMFormatDescriptionConformsToMPEG2VideoProfile)
            public static let temporalQuality = Self(rawValue: kCMFormatDescriptionExtension_TemporalQuality)
            public static let spatialQuality = Self(rawValue: kCMFormatDescriptionExtension_SpatialQuality)
            public static let version = Self(rawValue: kCMFormatDescriptionExtension_Version)
            public static let revisionLevel = Self(rawValue: kCMFormatDescriptionExtension_RevisionLevel)
            public static let vendor = Self(rawValue: kCMFormatDescriptionExtension_Vendor)
            public static let masteringDisplayColorVolume = Self(rawValue: kCMFormatDescriptionExtension_MasteringDisplayColorVolume)
            public static let contentLightLevelInfo = Self(rawValue: kCMFormatDescriptionExtension_ContentLightLevelInfo)
            public static let alternativeTransferCharacteristics = Self(rawValue: kCMFormatDescriptionExtension_AlternativeTransferCharacteristics)
            public static let auxiliaryTypeInfo = Self(rawValue: kCMFormatDescriptionExtension_AuxiliaryTypeInfo)
            public static let alphaChannelMode = Self(rawValue: kCMFormatDescriptionExtension_AlphaChannelMode)
            public static let containsAlphaChannel = Self(rawValue: kCMFormatDescriptionExtension_ContainsAlphaChannel)
            public static let displayFlags = Self(rawValue: kCMTextFormatDescriptionExtension_DisplayFlags)
            public static let backgroundColor = Self(rawValue: kCMTextFormatDescriptionExtension_BackgroundColor)
            public static let defaultTextBox = Self(rawValue: kCMTextFormatDescriptionExtension_DefaultTextBox)
            public static let defaultStyle = Self(rawValue: kCMTextFormatDescriptionExtension_DefaultStyle)
            public static let horizontalJustification = Self(rawValue: kCMTextFormatDescriptionExtension_HorizontalJustification)
            public static let verticalJustification = Self(rawValue: kCMTextFormatDescriptionExtension_VerticalJustification)
            public static let fontTable = Self(rawValue: kCMTextFormatDescriptionExtension_FontTable)
            public static let textJustification = Self(rawValue: kCMTextFormatDescriptionExtension_TextJustification)
            public static let defaultFontName = Self(rawValue: kCMTextFormatDescriptionExtension_DefaultFontName)
            public static let sourceReferenceName = Self(rawValue: kCMTimeCodeFormatDescriptionExtension_SourceReferenceName)
            public static let metadataKeyTable = Self(rawValue: kCMFormatDescriptionExtensionKey_MetadataKeyTable)
            public static let ambientViewingEnvironment = Self(rawValue: kCMFormatDescriptionExtension_AmbientViewingEnvironment)
            public static let bitsPerComponent = Self(rawValue: kCMFormatDescriptionExtension_BitsPerComponent)
            public static let convertedFromExternalSphericalTags = Self(rawValue: kCMFormatDescriptionExtension_ConvertedFromExternalSphericalTags)
            public static let viewPackingKind = Self(rawValue: kCMFormatDescriptionExtension_ViewPackingKind)
            public static let cameraCalibrationDataLensCollection = Self(rawValue: kCMFormatDescriptionExtension_CameraCalibrationDataLensCollection)
        }

        public struct Value: @unchecked Sendable {
            public var propertyListRepresentation: CFPropertyList
            public init(_ plist: CFPropertyList) { propertyListRepresentation = plist }
        }
    }
}

// (these came in after the rest of the keys)
extension CMFormatDescription.Extensions.Key {
    public static var protectedContentOriginalFormat: Self { Self(rawValue: kCMFormatDescriptionExtension_ProtectedContentOriginalFormat) }
    public static var contentColorVolume: Self { Self(rawValue: kCMFormatDescriptionExtension_ContentColorVolume) }
    public static var horizontalFieldOfView: Self { Self(rawValue: kCMFormatDescriptionExtension_HorizontalFieldOfView) }
    public static var logTransferFunction: Self { Self(rawValue: kCMFormatDescriptionExtension_LogTransferFunction) }
    public static var heroEye: Self { Self(rawValue: kCMFormatDescriptionExtension_HeroEye) }
    public static var stereoCameraBaseline: Self { Self(rawValue: kCMFormatDescriptionExtension_StereoCameraBaseline) }
    public static var horizontalDisparityAdjustment: Self { Self(rawValue: kCMFormatDescriptionExtension_HorizontalDisparityAdjustment) }
    public static var hasLeftStereoEyeView: Self { Self(rawValue: kCMFormatDescriptionExtension_HasLeftStereoEyeView) }
    public static var hasRightStereoEyeView: Self { Self(rawValue: kCMFormatDescriptionExtension_HasRightStereoEyeView) }
    public static var hasAdditionalViews: Self { Self(rawValue: kCMFormatDescriptionExtension_HasAdditionalViews) }
    public static var projectionKind: Self { Self(rawValue: kCMFormatDescriptionExtension_ProjectionKind) }
}

extension CMFormatDescription.Extensions.Value: Hashable {
    public static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.propertyListRepresentation, rhs.propertyListRepresentation) }
    public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(propertyListRepresentation)) }
}

extension CMFormatDescription.Extensions: Collection {
    public struct Index: @unchecked Sendable {
        fileprivate let base: Dictionary<CFString, CFPropertyList>.Index
    }

    public typealias Element = (key: CFString, value: CFPropertyList)
    public var startIndex: Index { Index(base: base.startIndex) }
    public var endIndex: Index { Index(base: base.endIndex) }
    public subscript(position: Index) -> (key: CFString, value: CFPropertyList) { base[position.base] }
    public func index(after i: Index) -> Index { Index(base: base.index(after: i.base)) }
}

extension CMFormatDescription.Extensions.Index: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.base == rhs.base }
}

extension CMFormatDescription.Extensions.Index: Comparable {
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.base < rhs.base }
}

extension CMFormatDescription.Extensions.Index: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(base) }
}

extension CMFormatDescription.Extensions: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.dictionary, rhs.dictionary) }
}

extension CMFormatDescription.Extensions: Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(CFHash(dictionary)) }
}

// MARK: - Values

extension CMFormatDescription.Extensions.Value {
    public static func number<T: Numeric>(_ value: T) -> Self { Self(value as! NSNumber) }
    public static func string(_ value: String) -> Self { Self(value as CFString) }
    public static func string(_ value: CFString) -> Self { Self(value) }
    public static func data(_ value: CFData) -> Self { Self(value) }

    // (the label is misspelt in the API)
    public static func cleanAperture<Width: Numeric, Height: Numeric, Horizontal: Numeric, Vertical: Numeric>(
        width: Width, height: Height, horizontalOffet: Horizontal, verticalOffset: Vertical
    ) -> Self {
        dictionary([kCMFormatDescriptionKey_CleanApertureWidth: width, kCMFormatDescriptionKey_CleanApertureHeight: height,
                    kCMFormatDescriptionKey_CleanApertureHorizontalOffset: horizontalOffet,
                    kCMFormatDescriptionKey_CleanApertureVerticalOffset: verticalOffset])
    }

    public static func cleanAperture(width: (numerator: Int, denominator: Int), height: (numerator: Int, denominator: Int),
                                     horizontalOffet: (numerator: Int, denominator: Int), verticalOffset: (numerator: Int, denominator: Int)) -> Self {
        func quotient(_ r: (numerator: Int, denominator: Int)) -> Double { Double(r.numerator) / Double(r.denominator) }
        func pair(_ r: (numerator: Int, denominator: Int)) -> [Int] { [r.numerator, r.denominator] }
        return dictionary([
            kCMFormatDescriptionKey_CleanApertureWidth: quotient(width), kCMFormatDescriptionKey_CleanApertureHeight: quotient(height),
            kCMFormatDescriptionKey_CleanApertureHorizontalOffset: quotient(horizontalOffet),
            kCMFormatDescriptionKey_CleanApertureVerticalOffset: quotient(verticalOffset),
            kCMFormatDescriptionKey_CleanApertureWidthRational: pair(width), kCMFormatDescriptionKey_CleanApertureHeightRational: pair(height),
            kCMFormatDescriptionKey_CleanApertureHorizontalOffsetRational: pair(horizontalOffet),
            kCMFormatDescriptionKey_CleanApertureVerticalOffsetRational: pair(verticalOffset),
        ])
    }

    public static func pixelAspectRatio<Horizontal: Numeric, Vertical: Numeric>(horizontalSpacing: Horizontal, verticalSpacing: Vertical) -> Self {
        dictionary([kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: horizontalSpacing,
                    kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: verticalSpacing])
    }

    public static func fieldDetail(_ fieldDetail: FieldDetail) -> Self { Self(fieldDetail.rawValue) }
    public static func colorPrimaries(_ colorPrimaries: ColorPrimaries) -> Self { Self(colorPrimaries.rawValue) }
    public static func transferFunction(_ transferFunction: TransferFunction) -> Self { Self(transferFunction.rawValue) }
    public static func yCbCrMatrix(_ yCbCrMatrix: YCbCrMatrix) -> Self { Self(yCbCrMatrix.rawValue) }
    public static func chromaLocation(_ chromaLocation: ChromaLocation) -> Self { Self(chromaLocation.rawValue) }
    public static func mpeg2VideoProfile(_ mpeg2VideoProfile: MPEG2VideoProfile) -> Self { number(Int32(bitPattern: mpeg2VideoProfile.rawValue)) }
    public static func vendor(_ vendor: Vendor) -> Self { Self(vendor.rawValue) }
    public static func vendor(_ fourCC: String) -> Self { string(fourCC) }
    public static func alphaChannelMode(_ alphaChannelMode: AlphaChannelMode) -> Self { Self(alphaChannelMode.rawValue) }
    public static func logTransferFunction(_ logTransferFunction: LogTransferFunction) -> Self { Self(logTransferFunction.rawValue) }
    public static func heroEye(_ heroEye: HeroEye) -> Self { Self(heroEye.rawValue) }
    public static func projectionKind(_ projectionKind: ProjectionKind) -> Self { Self(projectionKind.rawValue) }
    public static func viewPackingKind(_ viewPackingKind: ViewPackingKind) -> Self { Self(viewPackingKind.rawValue) }
    public static func cameraCalibrationDataLensCollection(_ value: CameraCalibrationDataLensCollection) -> Self { Self(value.rawValue) }

    public static func sourceReferenceName(value: String, langCode: Int) -> Self {
        dictionary([kCMTimeCodeFormatDescriptionKey_Value: value, kCMTimeCodeFormatDescriptionKey_LangCode: langCode])
    }
}

// MARK: Text

extension CMFormatDescription.Extensions.Value {
    /// QuickTime text's colors are 16-bit, and have no alpha.
    public static func qtTextColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> Self {
        dictionary([kCMTextFormatDescriptionColor_Red: red * 65535, kCMTextFormatDescriptionColor_Green: green * 65535,
                    kCMTextFormatDescriptionColor_Blue: blue * 65535])
    }

    /// 3GPP text's are 8-bit.
    public static func mobile3GPPTextColor(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> Self {
        dictionary([kCMTextFormatDescriptionColor_Red: red * 255, kCMTextFormatDescriptionColor_Green: green * 255,
                    kCMTextFormatDescriptionColor_Blue: blue * 255, kCMTextFormatDescriptionColor_Alpha: alpha * 255])
    }

    public static func fontTable(_ fontTable: [Int: String]) -> Self {
        Self(Dictionary(uniqueKeysWithValues: fontTable.map { ("\($0.key)", $0.value) }) as CFDictionary)
    }

    public static func qtTextDefaultStyle(startChar: Int, height: Int, ascent: Int, localFontID: Int, fontFace: FontFace, fontSize: Int,
                                          foregroundColor: Self, defaultFontName: String?) -> Self {
        dictionary([kCMTextFormatDescriptionStyle_StartChar: startChar, kCMTextFormatDescriptionStyle_Height: height,
                    kCMTextFormatDescriptionStyle_Ascent: ascent, kCMTextFormatDescriptionStyle_Font: localFontID,
                    kCMTextFormatDescriptionStyle_FontFace: Int(fontFace.rawValue), kCMTextFormatDescriptionStyle_FontSize: fontSize,
                    kCMTextFormatDescriptionStyle_ForegroundColor: foregroundColor.propertyListRepresentation,
                    kCMTextFormatDescriptionExtension_DefaultFontName: defaultFontName])
    }

    public static func mobile3GPPTextDefaultStyle(startChar: Int, endChar: Int, localFontID: Int, fontFace: FontFace, fontSize: Int,
                                                  foregroundColor: Self) -> Self {
        dictionary([kCMTextFormatDescriptionStyle_StartChar: startChar, kCMTextFormatDescriptionStyle_EndChar: endChar,
                    kCMTextFormatDescriptionStyle_Font: localFontID, kCMTextFormatDescriptionStyle_FontFace: Int(fontFace.rawValue),
                    kCMTextFormatDescriptionStyle_FontSize: fontSize,
                    kCMTextFormatDescriptionStyle_ForegroundColor: foregroundColor.propertyListRepresentation])
    }

    public static func textRect(top: Int, left: Int, bottom: Int, right: Int) -> Self {
        dictionary([kCMTextFormatDescriptionRect_Top: top, kCMTextFormatDescriptionRect_Left: left, kCMTextFormatDescriptionRect_Bottom: bottom,
                    kCMTextFormatDescriptionRect_Right: right])
    }

    public static func textDisplayFlags(_ textDisplayFlags: Set<TextDisplayFlags>) -> Self {
        number(textDisplayFlags.reduce(0) { $0 | $1.rawValue })
    }

    public static func textJustification(_ textJustification: TextJustification) -> Self { number(textJustification.rawValue) }

    public struct FontFace: OptionSet, _CMObjectiveCBridgeableWithRawValue, Sendable {
        public typealias RawValue = UInt8
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let bold = Self(rawValue: 1)
        public static let italic = Self(rawValue: 2)
        public static let underline = Self(rawValue: 4)
        public static let all = Self(rawValue: 7)
    }

    public struct TextDisplayFlags: _CMObjectiveCBridgeableWithRawValue, Sendable {
        public typealias RawValue = CMTextDisplayFlags
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: CMTextDisplayFlags
        public init(rawValue: CMTextDisplayFlags) { self.rawValue = rawValue }
        public var scrollDirection: TextDisplayFlags { TextDisplayFlags(rawValue: rawValue & Self.scrollDirectionMask.rawValue) }

        public static let scrollIn = Self(rawValue: kCMTextDisplayFlag_scrollIn)
        public static let scrollOut = Self(rawValue: kCMTextDisplayFlag_scrollOut)
        public static let scrollDirectionMask = Self(rawValue: kCMTextDisplayFlag_scrollDirectionMask)
        public static let scrollDirection_bottomToTop = Self(rawValue: kCMTextDisplayFlag_scrollDirection_bottomToTop)
        public static let scrollDirection_rightToLeft = Self(rawValue: kCMTextDisplayFlag_scrollDirection_rightToLeft)
        public static let scrollDirection_topToBottom = Self(rawValue: kCMTextDisplayFlag_scrollDirection_topToBottom)
        public static let scrollDirection_leftToRight = Self(rawValue: kCMTextDisplayFlag_scrollDirection_leftToRight)
        public static let continuousKaraoke = Self(rawValue: kCMTextDisplayFlag_continuousKaraoke)
        public static let writeTextVertically = Self(rawValue: kCMTextDisplayFlag_writeTextVertically)
        public static let fillTextRegion = Self(rawValue: kCMTextDisplayFlag_fillTextRegion)
        public static let obeySubtitleFormatting = Self(rawValue: kCMTextDisplayFlag_obeySubtitleFormatting)
        public static let forcedSubtitlesPresent = Self(rawValue: kCMTextDisplayFlag_forcedSubtitlesPresent)
        public static let allSubtitlesForced = Self(rawValue: kCMTextDisplayFlag_allSubtitlesForced)
    }

    public struct TextJustification: _CMObjectiveCBridgeableWithRawValue, Sendable {
        public typealias RawValue = Int8
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: Int8
        public init(rawValue: Int8) { self.rawValue = rawValue }

        public static let left = Self(rawValue: kCMTextJustification_left_top)
        public static let top = Self(rawValue: kCMTextJustification_left_top)
        public static let centered = Self(rawValue: kCMTextJustification_centered)
        public static let bottom = Self(rawValue: kCMTextJustification_bottom_right)
        public static let right = Self(rawValue: kCMTextJustification_bottom_right)
    }
}

// MARK: Named strings

extension CMFormatDescription.Extensions.Value {
    public struct FieldDetail: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let temporalTopFirst = Self(rawValue: kCMFormatDescriptionFieldDetail_TemporalTopFirst)
        public static let temporalBottomFirst = Self(rawValue: kCMFormatDescriptionFieldDetail_TemporalBottomFirst)
        public static let spatialFirstLineEarly = Self(rawValue: kCMFormatDescriptionFieldDetail_SpatialFirstLineEarly)
        public static let spatialFirstLineLate = Self(rawValue: kCMFormatDescriptionFieldDetail_SpatialFirstLineLate)
    }

    public struct ColorPrimaries: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let itu_R_709_2 = Self(rawValue: kCMFormatDescriptionColorPrimaries_ITU_R_709_2)
        public static let ebu_3213 = Self(rawValue: kCMFormatDescriptionColorPrimaries_EBU_3213)
        public static let smpte_C = Self(rawValue: kCMFormatDescriptionColorPrimaries_SMPTE_C)
        public static let dci_P3 = Self(rawValue: kCMFormatDescriptionColorPrimaries_DCI_P3)
        public static let p3_D65 = Self(rawValue: kCMFormatDescriptionColorPrimaries_P3_D65)
        public static let itu_R_2020 = Self(rawValue: kCMFormatDescriptionColorPrimaries_ITU_R_2020)
        public static let p22 = Self(rawValue: kCMFormatDescriptionColorPrimaries_P22)
    }

    public struct TransferFunction: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let itu_R_709_2 = Self(rawValue: kCMFormatDescriptionTransferFunction_ITU_R_709_2)
        public static let smpte_240M_1995 = Self(rawValue: kCMFormatDescriptionTransferFunction_SMPTE_240M_1995)
        public static let useGamma = Self(rawValue: kCMFormatDescriptionTransferFunction_UseGamma)
        public static let itu_R_2020 = Self(rawValue: kCMFormatDescriptionTransferFunction_ITU_R_2020)
        public static let smpte_ST_428_1 = Self(rawValue: kCMFormatDescriptionTransferFunction_SMPTE_ST_428_1)
        public static let smpte_ST_2084_PQ = Self(rawValue: kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)
        public static let itu_R_2100_HLG = Self(rawValue: kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG)
        public static let linear = Self(rawValue: kCMFormatDescriptionTransferFunction_Linear)
        public static let sRGB = Self(rawValue: kCMFormatDescriptionTransferFunction_sRGB)
    }

    public struct YCbCrMatrix: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let itu_R_709_2 = Self(rawValue: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)
        public static let itu_R_601_4 = Self(rawValue: kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4)
        public static let smpted_240M_1995 = Self(rawValue: kCMFormatDescriptionYCbCrMatrix_SMPTE_240M_1995)
        public static let itu_R_2020 = Self(rawValue: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020)
    }

    public struct ChromaLocation: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let left = Self(rawValue: kCMFormatDescriptionChromaLocation_Left)
        public static let center = Self(rawValue: kCMFormatDescriptionChromaLocation_Center)
        public static let topLeft = Self(rawValue: kCMFormatDescriptionChromaLocation_TopLeft)
        public static let top = Self(rawValue: kCMFormatDescriptionChromaLocation_Top)
        public static let bottomLeft = Self(rawValue: kCMFormatDescriptionChromaLocation_BottomLeft)
        public static let bottom = Self(rawValue: kCMFormatDescriptionChromaLocation_Bottom)
        public static let dv420 = Self(rawValue: kCMFormatDescriptionChromaLocation_DV420)
    }

    public struct Vendor: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let apple = Self(rawValue: kCMFormatDescriptionVendor_Apple)
    }

    public struct AlphaChannelMode: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let straightAlpha = Self(rawValue: kCMFormatDescriptionAlphaChannelMode_StraightAlpha)
        public static let premultipliedAlpha = Self(rawValue: kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha)
    }

    @frozen
    public struct LogTransferFunction: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let appleLog = Self(rawValue: kCMFormatDescriptionLogTransferFunction_AppleLog)
    }

    public struct HeroEye: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let left = Self(rawValue: kCMFormatDescriptionHeroEye_Left)
        public static let right = Self(rawValue: kCMFormatDescriptionHeroEye_Right)
    }

    public struct ProjectionKind: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let rectilinear = Self(rawValue: kCMFormatDescriptionProjectionKind_Rectilinear)
        public static let equirectangular = Self(rawValue: kCMFormatDescriptionProjectionKind_Equirectangular)
        public static let halfEquirectangular = Self(rawValue: kCMFormatDescriptionProjectionKind_HalfEquirectangular)
        public static let parametricImmersive = Self(rawValue: kCMFormatDescriptionProjectionKind_ParametricImmersive)
        public static let appleImmersiveVideo = Self(rawValue: kCMFormatDescriptionProjectionKind_AppleImmersiveVideo)
    }

    public struct ViewPackingKind: _CMObjectiveCBridgeableWithRawValue, @unchecked Sendable {
        public typealias RawValue = CFString
        public typealias _ObjectiveCType = CFString
        public var rawValue: CFString
        public init(rawValue: CFString) { self.rawValue = rawValue }

        public static let sideBySide = Self(rawValue: kCMFormatDescriptionViewPackingKind_SideBySide)
        public static let overUnder = Self(rawValue: kCMFormatDescriptionViewPackingKind_OverUnder)
    }

    public struct MPEG2VideoProfile: _CMFormatDescriptionFourCCConvertible, @unchecked Sendable {
        public typealias RawValue = FourCharCode
        public typealias _ObjectiveCType = NSNumber
        public var rawValue: FourCharCode
        public init(rawValue: FourCharCode) { self.rawValue = rawValue }
        public init(rawValue: Int32) { self.rawValue = FourCharCode(bitPattern: rawValue) }

        public static let hdv_720p30 = Self(rawValue: kCMMPEG2VideoProfile_HDV_720p30)
        public static let hdv_1080i60 = Self(rawValue: kCMMPEG2VideoProfile_HDV_1080i60)
        public static let hdv_1080i50 = Self(rawValue: kCMMPEG2VideoProfile_HDV_1080i50)
        public static let hdv_720p24 = Self(rawValue: kCMMPEG2VideoProfile_HDV_720p24)
        public static let hdv_720p25 = Self(rawValue: kCMMPEG2VideoProfile_HDV_720p25)
        public static let hdv_1080p24 = Self(rawValue: kCMMPEG2VideoProfile_HDV_1080p24)
        public static let hdv_1080p25 = Self(rawValue: kCMMPEG2VideoProfile_HDV_1080p25)
        public static let hdv_1080p30 = Self(rawValue: kCMMPEG2VideoProfile_HDV_1080p30)
        public static let hdv_720p60 = Self(rawValue: kCMMPEG2VideoProfile_HDV_720p60)
        public static let hdv_720p50 = Self(rawValue: kCMMPEG2VideoProfile_HDV_720p50)
        public static let xdcam_HD_1080i60_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_1080i60_VBR35)
        public static let xdcam_HD_1080i50_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_1080i50_VBR35)
        public static let xdcam_HD_1080p24_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_1080p24_VBR35)
        public static let xdcam_HD_1080p25_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_1080p25_VBR35)
        public static let xdcam_HD_1080p30_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_1080p30_VBR35)
        public static let xdcam_EX_720p24_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_720p24_VBR35)
        public static let xdcam_EX_720p25_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_720p25_VBR35)
        public static let xdcam_EX_720p30_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_720p30_VBR35)
        public static let xdcam_EX_720p50_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_720p50_VBR35)
        public static let xdcam_EX_720p60_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_720p60_VBR35)
        public static let xdcam_EX_1080i60_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_1080i60_VBR35)
        public static let xdcam_EX_1080i50_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_1080i50_VBR35)
        public static let xdcam_EX_1080p24_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_1080p24_VBR35)
        public static let xdcam_EX_1080p25_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_1080p25_VBR35)
        public static let xdcam_EX_1080p30_VBR35 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_EX_1080p30_VBR35)
        public static let xdcam_HD422_720p50_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_720p50_CBR50)
        public static let xdcam_HD422_720p60_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_720p60_CBR50)
        public static let xdcam_HD422_1080i60_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_1080i60_CBR50)
        public static let xdcam_HD422_1080i50_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_1080i50_CBR50)
        public static let xdcam_HD422_1080p24_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_1080p24_CBR50)
        public static let xdcam_HD422_1080p25_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_1080p25_CBR50)
        public static let xdcam_HD422_1080p30_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_1080p30_CBR50)
        public static let xdcam_HD_540p = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD_540p)
        public static let xdcam_HD422_540p = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_540p)
        public static let xdcam_HD422_720p24_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_720p24_CBR50)
        public static let xdcam_HD422_720p25_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_720p25_CBR50)
        public static let xdcam_HD422_720p30_CBR50 = Self(rawValue: kCMMPEG2VideoProfile_XDCAM_HD422_720p30_CBR50)
        public static let xf = Self(rawValue: kCMMPEG2VideoProfile_XF)
    }
}

// MARK: Content color volume

extension CMFormatDescription.Extensions.Value {
    /// The content color volume message: a byte of flags (0x20 primaries, 0x10 minimum,
    /// 0x08 maximum, 0x04 average luminance), then the parts present, little-endian.
    public struct ContentColorVolume: Sendable, Hashable, RawRepresentable {
        @frozen
        public struct ColorVolume: Sendable, Hashable, BitwiseCopyable {
            public var green: Int32
            public var blue: Int32
            public var red: Int32
            public init(green: Int32, blue: Int32, red: Int32) {
                self.green = green
                self.blue = blue
                self.red = red
            }
        }

        @frozen
        public struct ColorPrimaries: Sendable, Hashable, BitwiseCopyable {
            public var x: ColorVolume
            public var y: ColorVolume
            public init(x: ColorVolume, y: ColorVolume) {
                self.x = x
                self.y = y
            }
        }

        public var colorPrimaries: ColorPrimaries?
        public var minimumLuminance: UInt32?
        public var maximumLuminance: UInt32?
        public var averageLuminance: UInt32?

        public init(colorPrimaries: ColorPrimaries? = nil, minimumLuminance: UInt32? = nil, maximumLuminance: UInt32? = nil, averageLuminance: UInt32? = nil) {
            self.colorPrimaries = colorPrimaries
            self.minimumLuminance = minimumLuminance
            self.maximumLuminance = maximumLuminance
            self.averageLuminance = averageLuminance
        }

        public var rawValue: CMFormatDescription.Extensions.Value {
            var flags: UInt8 = 0
            var words: [UInt32] = []
            if let p = colorPrimaries {
                flags |= 0x20
                words += [p.x.green, p.x.blue, p.x.red, p.y.green, p.y.blue, p.y.red].map(UInt32.init(bitPattern:))
            }
            for (bit, luminance) in [(0x10 as UInt8, minimumLuminance), (0x08, maximumLuminance), (0x04, averageLuminance)] {
                guard let luminance else { continue }
                flags |= bit
                words.append(luminance)
            }
            return .init(Data([flags] + words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }) as CFData)
        }

        public init?(rawValue: CMFormatDescription.Extensions.Value) {
            guard let bytes = (rawValue.propertyListRepresentation as? Data).map(Array.init), bytes.count > 1 else { return nil }
            var rest = bytes.dropFirst()
            var short = false
            func word() -> UInt32 {
                guard rest.count >= 4 else { short = true; return 0 }
                defer { rest = rest.dropFirst(4) }
                return rest.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
            }
            func volume() -> ColorVolume {
                let (green, blue, red) = (word(), word(), word())
                return ColorVolume(green: Int32(bitPattern: green), blue: Int32(bitPattern: blue), red: Int32(bitPattern: red))
            }
            if bytes[0] & 0x20 != 0 {
                let x = volume()
                colorPrimaries = ColorPrimaries(x: x, y: volume())
            }
            if bytes[0] & 0x10 != 0 { minimumLuminance = word() }
            if bytes[0] & 0x08 != 0 { maximumLuminance = word() }
            if bytes[0] & 0x04 != 0 { averageLuminance = word() }
            if short { return nil }
        }
    }
}

// MARK: Camera calibration

/// An enum's cases by the constants they stand for.
private func match<Case>(_ string: CFString, _ cases: [(CFString, Case)]) -> Case? { cases.first { CFEqual($0.0, string) }?.1 }

private func floats(_ value: Any?, _ count: Int) -> [Float]? {
    guard let numbers = value as? [NSNumber], numbers.count == count else { return nil }
    return numbers.map(\.floatValue)
}

extension CMFormatDescription.Extensions.Value {
    /// The lenses of an immersive camera, as kCMFormatDescriptionExtension_CameraCalibrationDataLensCollection
    /// documents them: an array of one dictionary for each.
    public enum CameraCalibrationDataLensCollection: Sendable, RawRepresentable {
        public enum AlgorithmKind: Sendable, RawRepresentable {
            case parametric

            private static let names = [(kCMFormatDescriptionCameraCalibrationLensAlgorithmKind_ParametricLens, Self.parametric)]
            public var rawValue: CFString { Self.names[0].0 }
            public init?(rawValue: CFString) {
                guard let kind = match(rawValue, Self.names) else { return nil }
                self = kind
            }
        }

        public enum LensRole: Sendable, RawRepresentable {
            case mono
            case left
            case right

            private static let names = [(kCMFormatDescriptionCameraCalibrationLensRole_Mono, Self.mono), (kCMFormatDescriptionCameraCalibrationLensRole_Left, .left),
                                        (kCMFormatDescriptionCameraCalibrationLensRole_Right, .right)]
            public var rawValue: CFString {
                switch self {
                case .mono: return Self.names[0].0
                case .left: return Self.names[1].0
                case .right: return Self.names[2].0
                }
            }
            public init?(rawValue: CFString) {
                guard let role = match(rawValue, Self.names) else { return nil }
                self = role
            }
        }

        public enum LensDomain: Sendable, RawRepresentable {
            case color

            private static let names = [(kCMFormatDescriptionCameraCalibrationLensDomain_Color, Self.color)]
            public var rawValue: CFString { Self.names[0].0 }
            public init?(rawValue: CFString) {
                guard let domain = match(rawValue, Self.names) else { return nil }
                self = domain
            }
        }

        public enum ExtrinsicOriginSource: Sendable, RawRepresentable {
            case stereoCameraSystemBaseline

            private static let names = [(kCMFormatDescriptionCameraCalibrationExtrinsicOriginSource_StereoCameraSystemBaseline, Self.stereoCameraSystemBaseline)]
            public var rawValue: CFString { Self.names[0].0 }
            public init?(rawValue: CFString) {
                guard let source = match(rawValue, Self.names) else { return nil }
                self = source
            }
        }

        public struct Calibration: Sendable, RawRepresentable {
            public var algorithmKind: AlgorithmKind
            public var identifier: Int32
            public var domain: LensDomain
            public var role: LensRole
            public var distortionCoefficients: SIMD4<Float>
            public var xFrameAdjustmentsPolynomial: SIMD3<Float>
            public var yFrameAdjustmentsPolynomial: SIMD3<Float>
            public var radialAngleLimit: Float
            public var intrinsicMatrix: simd_float3x3
            public var intrinsicMatrixProjectionOffset: Float
            public var intrinsicMatrixReferenceDimensions: CGSize
            public var extrinsicOriginSource: ExtrinsicOriginSource
            public var extrinsicOrientationQuaternion: SIMD3<Float>

            public init(algorithmKind: AlgorithmKind, identifier: Int32, domain: LensDomain, role: LensRole, distortionCoefficients: SIMD4<Float>, xFrameAdjustmentsPolynomial: SIMD3<Float>, yFrameAdjustmentsPolynomial: SIMD3<Float>, radialAngleLimit: Float, intrinsicMatrix: simd_float3x3, intrinsicMatrixProjectionOffset: Float, intrinsicMatrixReferenceDimensions: CGSize, extrinsicOriginSource: ExtrinsicOriginSource, extrinsicOrientationQuaternion: SIMD3<Float>) {
                self.algorithmKind = algorithmKind
                self.identifier = identifier
                self.domain = domain
                self.role = role
                self.distortionCoefficients = distortionCoefficients
                self.xFrameAdjustmentsPolynomial = xFrameAdjustmentsPolynomial
                self.yFrameAdjustmentsPolynomial = yFrameAdjustmentsPolynomial
                self.radialAngleLimit = radialAngleLimit
                self.intrinsicMatrix = intrinsicMatrix
                self.intrinsicMatrixProjectionOffset = intrinsicMatrixProjectionOffset
                self.intrinsicMatrixReferenceDimensions = intrinsicMatrixReferenceDimensions
                self.extrinsicOriginSource = extrinsicOriginSource
                self.extrinsicOrientationQuaternion = extrinsicOrientationQuaternion
            }

            public var rawValue: CFDictionary {
                func list(_ vector: some SIMD<Float>) -> [Float] { vector.indices.map { vector[$0] } }
                let matrix = withUnsafeBytes(of: intrinsicMatrix) { Data($0) }
                return [
                    kCMFormatDescriptionCameraCalibration_LensAlgorithmKind: algorithmKind.rawValue,
                    kCMFormatDescriptionCameraCalibration_LensIdentifier: identifier,
                    kCMFormatDescriptionCameraCalibration_LensDomain: domain.rawValue,
                    kCMFormatDescriptionCameraCalibration_LensRole: role.rawValue,
                    kCMFormatDescriptionCameraCalibration_LensDistortions: list(distortionCoefficients),
                    kCMFormatDescriptionCameraCalibration_LensFrameAdjustmentsPolynomialX: list(xFrameAdjustmentsPolynomial),
                    kCMFormatDescriptionCameraCalibration_LensFrameAdjustmentsPolynomialY: list(yFrameAdjustmentsPolynomial),
                    kCMFormatDescriptionCameraCalibration_RadialAngleLimit: radialAngleLimit,
                    kCMFormatDescriptionCameraCalibration_IntrinsicMatrix: matrix,
                    kCMFormatDescriptionCameraCalibration_IntrinsicMatrixProjectionOffset: intrinsicMatrixProjectionOffset,
                    kCMFormatDescriptionCameraCalibration_IntrinsicMatrixReferenceDimensions: intrinsicMatrixReferenceDimensions.dictionaryRepresentation,
                    kCMFormatDescriptionCameraCalibration_ExtrinsicOriginSource: extrinsicOriginSource.rawValue,
                    kCMFormatDescriptionCameraCalibration_ExtrinsicOrientationQuaternion: list(extrinsicOrientationQuaternion),
                ] as [CFString: Any] as CFDictionary
            }

            public init?(rawValue: CFDictionary) {
                guard let d = rawValue as? [String: Any] else { return nil }
                func string(_ key: CFString) -> CFString { (d[key as String] as? String ?? "") as CFString }
                func number(_ key: CFString) -> NSNumber? { d[key as String] as? NSNumber }
                guard let kind = AlgorithmKind(rawValue: string(kCMFormatDescriptionCameraCalibration_LensAlgorithmKind)),
                      let identifier = number(kCMFormatDescriptionCameraCalibration_LensIdentifier),
                      let domain = LensDomain(rawValue: string(kCMFormatDescriptionCameraCalibration_LensDomain)),
                      let role = LensRole(rawValue: string(kCMFormatDescriptionCameraCalibration_LensRole)),
                      let distortions = floats(d[kCMFormatDescriptionCameraCalibration_LensDistortions as String], 4),
                      let x = floats(d[kCMFormatDescriptionCameraCalibration_LensFrameAdjustmentsPolynomialX as String], 3),
                      let y = floats(d[kCMFormatDescriptionCameraCalibration_LensFrameAdjustmentsPolynomialY as String], 3),
                      let limit = number(kCMFormatDescriptionCameraCalibration_RadialAngleLimit),
                      let matrix = d[kCMFormatDescriptionCameraCalibration_IntrinsicMatrix as String] as? Data,
                      matrix.count == MemoryLayout<simd_float3x3>.size,
                      let offset = number(kCMFormatDescriptionCameraCalibration_IntrinsicMatrixProjectionOffset),
                      let dimensions = d[kCMFormatDescriptionCameraCalibration_IntrinsicMatrixReferenceDimensions as String] as? NSDictionary,
                      let size = CGSize(dictionaryRepresentation: dimensions),
                      let origin = ExtrinsicOriginSource(rawValue: string(kCMFormatDescriptionCameraCalibration_ExtrinsicOriginSource)),
                      let quaternion = floats(d[kCMFormatDescriptionCameraCalibration_ExtrinsicOrientationQuaternion as String], 3) else { return nil }
                self.init(algorithmKind: kind, identifier: identifier.int32Value, domain: domain, role: role, distortionCoefficients: .init(distortions),
                          xFrameAdjustmentsPolynomial: .init(x), yFrameAdjustmentsPolynomial: .init(y), radialAngleLimit: limit.floatValue,
                          intrinsicMatrix: matrix.withUnsafeBytes { $0.loadUnaligned(as: simd_float3x3.self) }, intrinsicMatrixProjectionOffset: offset.floatValue,
                          intrinsicMatrixReferenceDimensions: size, extrinsicOriginSource: origin, extrinsicOrientationQuaternion: .init(quaternion))
            }
        }

        case mono(Calibration)
        case stereo(left: Calibration, right: Calibration)

        public var rawValue: CFArray {
            switch self {
            case .mono(let lens): return [lens.rawValue] as CFArray
            case .stereo(let left, let right): return [left.rawValue, right.rawValue] as CFArray
            }
        }

        public init?(rawValue: CFArray) {
            let lenses = (rawValue as? [CFDictionary] ?? []).compactMap(Calibration.init)
            guard lenses.count == CFArrayGetCount(rawValue) else { return nil }
            if lenses.count == 1, lenses[0].role == .mono {
                self = .mono(lenses[0])
            } else if lenses.count == 2, let left = lenses.first(where: { $0.role == .left }), let right = lenses.first(where: { $0.role == .right }) {
                self = .stereo(left: left, right: right)
            } else {
                return nil
            }
        }
    }
}
