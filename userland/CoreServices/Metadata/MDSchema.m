/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MDSchema (MDSchema.h): the public attributes, with their types and names. The table is what macOS 26.4's calls say of
 * each. Finch has no descriptions of attributes, which the API has an answer for: NULL. What belongs to a type of
 * content follows the groups in Apple's documentation of the attributes, and there is no exporter for any.
 */
#import "Metadata_Finch.h"

enum type { kText, kNumber, kDate, kBoolean, kUndeclared };

static const struct attribute {
    const CFStringRef *attribute;
    enum type type;
    bool several;
    CFStringRef name;
} attributes[] = {
    {&kMDItemAttributeChangeDate, kDate, false, NULL},
    {&kMDItemContentType, kText, false, NULL},
    {&kMDItemContentTypeTree, kText, true, NULL},
    {&kMDItemKeywords, kText, true, CFSTR("Keywords")},
    {&kMDItemTitle, kText, false, CFSTR("Title")},
    {&kMDItemAuthors, kText, true, CFSTR("Authors")},
    {&kMDItemEditors, kText, true, CFSTR("Editors")},
    {&kMDItemParticipants, kText, true, CFSTR("Participants")},
    {&kMDItemProjects, kText, true, CFSTR("Projects")},
    {&kMDItemWhereFroms, kText, true, CFSTR("Where from")},
    {&kMDItemComment, kText, false, CFSTR("Comment")},
    {&kMDItemCopyright, kText, false, CFSTR("Copyright")},
    {&kMDItemLastUsedDate, kDate, false, CFSTR("Last opened")},
    {&kMDItemContentCreationDate, kDate, false, CFSTR("Content created")},
    {&kMDItemContentModificationDate, kDate, false, CFSTR("Content modified")},
    {&kMDItemDateAdded, kDate, false, CFSTR("Date added")},
    {&kMDItemDurationSeconds, kNumber, false, CFSTR("Duration")},
    {&kMDItemContactKeywords, kText, true, CFSTR("Contact keywords")},
    {&kMDItemVersion, kText, false, CFSTR("Version")},
    {&kMDItemPixelHeight, kNumber, false, CFSTR("Pixel height")},
    {&kMDItemXMPCredit, kText, false, CFSTR("Credit")},
    {&kMDItemXMPDigitalSourceType, kText, false, CFSTR("Content Creator")},
    {&kMDItemPixelWidth, kNumber, false, CFSTR("Pixel width")},
    {&kMDItemPixelCount, kNumber, false, CFSTR("Pixel count")},
    {&kMDItemColorSpace, kText, false, CFSTR("Color space")},
    {&kMDItemBitsPerSample, kNumber, false, CFSTR("Bits per sample")},
    {&kMDItemFlashOnOff, kBoolean, false, CFSTR("Flash")},
    {&kMDItemFocalLength, kNumber, false, CFSTR("Focal length")},
    {&kMDItemAcquisitionMake, kText, false, CFSTR("Device make")},
    {&kMDItemAcquisitionModel, kText, false, CFSTR("Device model")},
    {&kMDItemISOSpeed, kNumber, false, CFSTR("ISO speed")},
    {&kMDItemOrientation, kNumber, false, CFSTR("Orientation")},
    {&kMDItemLayerNames, kText, true, CFSTR("Layers")},
    {&kMDItemWhiteBalance, kNumber, false, CFSTR("White balance")},
    {&kMDItemAperture, kNumber, false, CFSTR("Aperture value")},
    {&kMDItemProfileName, kText, false, CFSTR("Color profile")},
    {&kMDItemResolutionWidthDPI, kNumber, false, CFSTR("Resolution width")},
    {&kMDItemResolutionHeightDPI, kNumber, false, CFSTR("Resolution height")},
    {&kMDItemExposureMode, kNumber, false, CFSTR("Exposure mode")},
    {&kMDItemExposureTimeSeconds, kNumber, false, CFSTR("Exposure time")},
    {&kMDItemEXIFVersion, kText, false, CFSTR("EXIF version")},
    {&kMDItemLensModel, kText, false, CFSTR("Lens model")},
    {&kMDItemEXIFGPSVersion, kText, false, CFSTR("EXIF GPS version")},
    {&kMDItemAltitude, kNumber, false, CFSTR("Altitude")},
    {&kMDItemLatitude, kNumber, false, CFSTR("Latitude")},
    {&kMDItemLongitude, kNumber, false, CFSTR("Longitude")},
    {&kMDItemNamedLocation, kText, false, CFSTR("Location")},
    {&kMDItemMediaExtensions, kText, true, CFSTR("Media extensions")},
    {&kMDItemCodecs, kText, true, CFSTR("Codecs")},
    {&kMDItemMediaTypes, kText, true, CFSTR("Media types")},
    {&kMDItemStreamable, kBoolean, false, CFSTR("Streamable")},
    {&kMDItemTotalBitRate, kNumber, false, CFSTR("Total bit rate")},
    {&kMDItemVideoBitRate, kNumber, false, CFSTR("Video bit rate")},
    {&kMDItemAudioBitRate, kNumber, false, CFSTR("Audio bit rate")},
    {&kMDItemDeliveryType, kText, false, CFSTR("Delivery type")},
    {&kMDItemAlbum, kText, false, CFSTR("Album")},
    {&kMDItemHasAlphaChannel, kBoolean, false, CFSTR("Alpha channel")},
    {&kMDItemRedEyeOnOff, kBoolean, false, CFSTR("Red eye")},
    {&kMDItemMeteringMode, kText, false, CFSTR("Metering mode")},
    {&kMDItemMaxAperture, kNumber, false, CFSTR("Max aperture")},
    {&kMDItemFNumber, kNumber, false, CFSTR("F number")},
    {&kMDItemExposureProgram, kText, false, CFSTR("Exposure program")},
    {&kMDItemExposureTimeString, kUndeclared, false, CFSTR("Exposure time")},
    {&kMDItemHeadline, kText, false, CFSTR("Headline")},
    {&kMDItemInstructions, kText, false, CFSTR("Instructions")},
    {&kMDItemCity, kText, false, CFSTR("City")},
    {&kMDItemStateOrProvince, kText, false, CFSTR("State or Province")},
    {&kMDItemCountry, kText, false, CFSTR("Region")},
    {&kMDItemFSName, kText, false, CFSTR("Filename")},
    {&kMDItemDisplayName, kText, false, CFSTR("Display name")},
    {&kMDItemPath, kText, false, CFSTR("File pathname")},
    {&kMDItemFSSize, kNumber, false, CFSTR("File size")},
    {&kMDItemFSCreationDate, kDate, false, CFSTR("Created")},
    {&kMDItemFSContentChangeDate, kDate, false, CFSTR("Modified")},
    {&kMDItemFSOwnerUserID, kNumber, false, CFSTR("Owner")},
    {&kMDItemFSOwnerGroupID, kNumber, false, CFSTR("Group")},
    {&kMDItemFSExists, kBoolean, false, NULL},
    {&kMDItemFSIsReadable, kBoolean, false, NULL},
    {&kMDItemFSIsWriteable, kBoolean, false, NULL},
    {&kMDItemFSHasCustomIcon, kBoolean, false, CFSTR("Custom Icon")},
    {&kMDItemFSIsExtensionHidden, kBoolean, false, CFSTR("File extension hidden")},
    {&kMDItemFSIsStationery, kBoolean, false, CFSTR("Stationery")},
    {&kMDItemFSInvisible, kBoolean, false, CFSTR("File invisible")},
    {&kMDItemFSLabel, kNumber, false, CFSTR("File label")},
    {&kMDItemFSNodeCount, kNumber, false, CFSTR("Number of items")},
    {&kMDItemTextContent, kText, false, CFSTR("Text content")},
    {&kMDItemAudioSampleRate, kNumber, false, CFSTR("Sample rate")},
    {&kMDItemAudioChannelCount, kNumber, false, CFSTR("Audio channels")},
    {&kMDItemTempo, kNumber, false, CFSTR("Tempo")},
    {&kMDItemKeySignature, kText, false, CFSTR("Key signature")},
    {&kMDItemTimeSignature, kText, false, CFSTR("Time signature")},
    {&kMDItemAudioEncodingApplication, kText, false, CFSTR("Audio encoding application")},
    {&kMDItemComposer, kText, false, CFSTR("Composer")},
    {&kMDItemLyricist, kText, false, CFSTR("Lyricist")},
    {&kMDItemAudioTrackNumber, kNumber, false, CFSTR("Track number")},
    {&kMDItemRecordingDate, kDate, false, CFSTR("Recording date")},
    {&kMDItemMusicalGenre, kText, false, CFSTR("Musical genre")},
    {&kMDItemIsGeneralMIDISequence, kBoolean, false, CFSTR("General MIDI sequence")},
    {&kMDItemRecordingYear, kNumber, false, CFSTR("Year recorded")},
    {&kMDItemOrganizations, kText, true, CFSTR("Organizations")},
    {&kMDItemLanguages, kText, true, CFSTR("Languages")},
    {&kMDItemRights, kText, false, CFSTR("Rights")},
    {&kMDItemPublishers, kText, true, CFSTR("Publishers")},
    {&kMDItemContributors, kText, true, CFSTR("Contributors")},
    {&kMDItemCoverage, kText, false, CFSTR("Coverage")},
    {&kMDItemSubject, kText, false, CFSTR("Subject")},
    {&kMDItemTheme, kText, false, CFSTR("Theme")},
    {&kMDItemDescription, kText, false, CFSTR("Description")},
    {&kMDItemIdentifier, kText, false, CFSTR("Identifier")},
    {&kMDItemAudiences, kText, true, CFSTR("Audiences")},
    {&kMDItemNumberOfPages, kNumber, false, CFSTR("Pages")},
    {&kMDItemPageWidth, kNumber, false, CFSTR("Page width")},
    {&kMDItemPageHeight, kNumber, false, CFSTR("Page height")},
    {&kMDItemSecurityMethod, kText, false, CFSTR("Security")},
    {&kMDItemCreator, kText, false, CFSTR("Content Creator")},
    {&kMDItemEncodingApplications, kText, true, CFSTR("Encoding software")},
    {&kMDItemDueDate, kDate, false, CFSTR("Due date")},
    {&kMDItemStarRating, kNumber, false, CFSTR("Rating")},
    {&kMDItemPhoneNumbers, kText, true, CFSTR("Phone number")},
    {&kMDItemEmailAddresses, kText, true, CFSTR("Email addresses")},
    {&kMDItemInstantMessageAddresses, kText, true, CFSTR("Instant message addresses")},
    {&kMDItemKind, kText, false, CFSTR("Kind")},
    {&kMDItemRecipients, kText, true, CFSTR("Recipients")},
    {&kMDItemFinderComment, kText, false, CFSTR("Spotlight comment")},
    {&kMDItemFonts, kText, true, CFSTR("Fonts")},
    {&kMDItemAppleLoopsRootKey, kText, false, CFSTR("Loop original key")},
    {&kMDItemAppleLoopsKeyFilterType, kText, false, CFSTR("Loop scale type")},
    {&kMDItemAppleLoopsLoopMode, kText, false, CFSTR("Loop file type")},
    {&kMDItemAppleLoopDescriptors, kText, true, CFSTR("Loop descriptors")},
    {&kMDItemMusicalInstrumentCategory, kText, false, CFSTR("Instrument category")},
    {&kMDItemMusicalInstrumentName, kText, false, CFSTR("Instrument name")},
    {&kMDItemCFBundleIdentifier, kText, false, NULL},
    {&kMDItemSupportFileType, kText, true, NULL},
    {&kMDItemInformation, kText, false, CFSTR("Movie information")},
    {&kMDItemDirector, kText, false, CFSTR("Director")},
    {&kMDItemProducer, kText, false, CFSTR("Producer")},
    {&kMDItemGenre, kText, false, CFSTR("Genre")},
    {&kMDItemPerformers, kText, true, CFSTR("Performers")},
    {&kMDItemOriginalFormat, kText, false, CFSTR("Original Format")},
    {&kMDItemOriginalSource, kText, false, CFSTR("Original Source")},
    {&kMDItemAuthorEmailAddresses, kText, true, CFSTR("Author Email addresses")},
    {&kMDItemRecipientEmailAddresses, kText, true, CFSTR("Recipient Email addresses")},
    {&kMDItemAuthorAddresses, kText, true, CFSTR("Author addresses")},
    {&kMDItemRecipientAddresses, kText, true, CFSTR("Recipient addresses")},
    {&kMDItemURL, kText, false, CFSTR("URL")},
    {&kMDItemIsLikelyJunk, kBoolean, false, CFSTR("Is Junk")},
    {&kMDItemExecutableArchitectures, kText, true, CFSTR("Executable Architectures")},
    {&kMDItemExecutablePlatform, kText, false, CFSTR("Executable Platform")},
    {&kMDItemApplicationCategories, kText, true, CFSTR("Application Categories")},
    {&kMDItemIsApplicationManaged, kBoolean, false, CFSTR("Is Application Managed")},
};
enum { kCount = sizeof attributes / sizeof *attributes };

static const struct attribute *
find(CFStringRef name)
{
    for (int i = 0; name && i < kCount; i++)
        if (CFEqual(*attributes[i].attribute, name))
            return &attributes[i];
    return NULL;
}

CFArrayRef
MDSchemaCopyAllAttributes(void)
{
    CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (int i = 0; i < kCount; i++)
        if (attributes[i].type != kUndeclared)
            CFArrayAppendValue(all, *attributes[i].attribute);
    return all;
}

CFDictionaryRef
MDSchemaCopyMetaAttributesForAttribute(CFStringRef name)
{
    const struct attribute *found = find(name);
    if (!found || found->type == kUndeclared)
        return NULL;
    CFTypeID type = found->type == kText ? CFStringGetTypeID() : found->type == kNumber ? CFNumberGetTypeID() : found->type == kDate ? CFDateGetTypeID() : CFBooleanGetTypeID();
    return (CFDictionaryRef)[@{(id)kMDAttributeName: (id)name, (id)kMDAttributeType: @(type), (id)kMDAttributeMultiValued: @(found->several)} copy];
}

CFStringRef
MDSchemaCopyDisplayNameForAttribute(CFStringRef name)
{
    const struct attribute *found = find(name);
    return found && found->name ? CFRetain(found->name) : NULL;
}

CFStringRef MDSchemaCopyDisplayDescriptionForAttribute(CFStringRef name) { return NULL; }

CFDictionaryRef
MDSchemaCopyAttributesForContentType(CFStringRef type)
{
    @autoreleasepool {
        NSArray *common = @[(id)kMDItemTitle, (id)kMDItemAuthors, (id)kMDItemKeywords, (id)kMDItemComment, (id)kMDItemCopyright, (id)kMDItemWhereFroms, (id)kMDItemLastUsedDate];
        NSArray *image = @[(id)kMDItemPixelHeight, (id)kMDItemPixelWidth, (id)kMDItemColorSpace, (id)kMDItemProfileName, (id)kMDItemBitsPerSample, (id)kMDItemHasAlphaChannel, (id)kMDItemOrientation, (id)kMDItemResolutionWidthDPI, (id)kMDItemResolutionHeightDPI, (id)kMDItemAcquisitionMake, (id)kMDItemAcquisitionModel, (id)kMDItemLensModel, (id)kMDItemFocalLength, (id)kMDItemFNumber, (id)kMDItemAperture, (id)kMDItemMaxAperture, (id)kMDItemExposureTimeSeconds, (id)kMDItemExposureMode, (id)kMDItemExposureProgram, (id)kMDItemISOSpeed, (id)kMDItemFlashOnOff, (id)kMDItemRedEyeOnOff, (id)kMDItemWhiteBalance, (id)kMDItemMeteringMode, (id)kMDItemEXIFVersion, (id)kMDItemLayerNames, (id)kMDItemAltitude, (id)kMDItemLatitude, (id)kMDItemLongitude, (id)kMDItemCity, (id)kMDItemStateOrProvince, (id)kMDItemCountry];
        NSArray *sound = @[(id)kMDItemDurationSeconds, (id)kMDItemAudioBitRate, (id)kMDItemAudioSampleRate, (id)kMDItemAudioChannelCount, (id)kMDItemAudioEncodingApplication, (id)kMDItemAlbum, (id)kMDItemAudioTrackNumber, (id)kMDItemComposer, (id)kMDItemLyricist, (id)kMDItemMusicalGenre, (id)kMDItemRecordingDate, (id)kMDItemRecordingYear, (id)kMDItemKeySignature, (id)kMDItemTimeSignature, (id)kMDItemTempo];
        NSArray *film = @[(id)kMDItemDurationSeconds, (id)kMDItemPixelHeight, (id)kMDItemPixelWidth, (id)kMDItemCodecs, (id)kMDItemMediaTypes, (id)kMDItemTotalBitRate, (id)kMDItemVideoBitRate, (id)kMDItemAudioBitRate, (id)kMDItemStreamable, (id)kMDItemDeliveryType, (id)kMDItemDirector, (id)kMDItemProducer, (id)kMDItemPerformers, (id)kMDItemGenre];
        NSArray *document = @[(id)kMDItemSubject, (id)kMDItemDescription, (id)kMDItemNumberOfPages, (id)kMDItemPageWidth, (id)kMDItemPageHeight, (id)kMDItemSecurityMethod, (id)kMDItemCreator, (id)kMDItemEncodingApplications, (id)kMDItemLanguages, (id)kMDItemFonts];
        NSArray *program = @[(id)kMDItemVersion, (id)kMDItemKind, (id)kMDItemCFBundleIdentifier, (id)kMDItemExecutableArchitectures, (id)kMDItemExecutablePlatform];
        NSDictionary<NSString *, NSArray *> *groups = @{
            @"public.image": image, @"public.audio": sound, @"public.movie": film, @"com.adobe.pdf": document,
            @"public.composite-content": document, @"public.text": document, @"com.apple.application": program,
        };
        NSArray *own = groups[(NSString *)type];
        if (!own)
            return NULL;
        NSArray *fixed = @[(id)kMDItemPath, (id)kMDItemDisplayName, (id)kMDItemKind, (id)kMDItemContentType, (id)kMDItemContentTypeTree, (id)kMDItemAttributeChangeDate, (id)kMDItemLastUsedDate, (id)kMDItemTextContent];
        return (CFDictionaryRef)[@{(id)kMDAttributeAllValues: [common arrayByAddingObjectsFromArray:own], (id)kMDAttributeDisplayValues: [common arrayByAddingObjectsFromArray:own],
                                   (id)kMDAttributeReadOnlyValues: fixed, (id)kMDExporterAvaliable: @NO} copy];
    }
}
