/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metadata-query-test: MDQuery, MDSchema and MDLabel as far as they go without an index: which strings are
 * expressions, what a query says of itself, a search that finds nothing, the attributes' types and names, and labels
 * where there are none. (What a search finds is in metadata-query-finch-test.)
 */
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>

static NSString *
flat(CFTypeRef object)
{
    NSString *text = object ? [(id)object description] : @"none";
    return [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
}

static void
noted(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info)
{
    printf("  %s, %ld results, complete %d\n", [(NSString *)name UTF8String], (long)MDQueryGetResultCount((MDQueryRef)object), MDQueryIsGatheringComplete((MDQueryRef)object));
}

int main(void)
{
    @autoreleasepool {
        Dl_info library;
        dladdr((const void *)MDQueryCreate, &library);
        printf("%s\n", library.dli_fname);

        static const char *const strings[] = {
            "",
            "a == 1 && b == 2",
            "kMDItemFSName == 'a.txt'",
            "kMDItemFSName = 'x'",
            "kMDItemFSName ==",
            "!(a == 1)",
            "!a == 1",
            "* == 'foo'",
            "** == 'foo'",
            "foo",
            "kMDItemFSName == '*.txt'cdw",
            "a > $time.today(-1)",
            "a > $time.iso(2020-01-01T00:00:00Z)",
            "NOT a == 1",
            "a LIKE 'x'",
            "FieldEquals(a,1)",
            "'a' == 'b'",
            "a == 1 AND",
            "a == 1 &&",
            "a == 1 ||",
            "a == 1 & b",
            "a == 1 zz (",
            "(a == 1",
            "a == 1)",
            "true && a == 1",
            "foo == ",
            "== 1",
            "a == 'x",
            "a <> ",
            "InRange(a,1)",
            "InRange(a,1,2",
            "InRange(a, 'b', 'c')",
            "a == (1)",
            "a == b == c",
            "!",
            "!!a == 1",
            "a ! = 1",
            "a == 1 | b == 1",
            "a == *",
            "* == *",
            "a == ''",
            "a > 'x'",
            "a => 1",
            "a =< 1",
            "true false",
            "TRUE",
            "$x == 1",
            "a.b == 1",
            "a-b == 1",
            "a == 1.2.3",
            "a == @",
            "a == #",
            "a==1;",
            "a == 'x'  c",
            "a == 1 or b == 2",
            "a == 1 not b",
            "a == 1 'x'",
            "",
            "\n",
            "a == $time.now(",
            "a == $time",
            "a==1&&&b==1",
            "1 == 1",
            "a == InRange(b,1,2)",
        };
        for (size_t i = 0; i < sizeof strings / sizeof *strings; i++) {
            MDQueryRef query = MDQueryCreate(NULL, (CFStringRef)@(strings[i]), NULL, NULL);
            printf("%s: %d\n", strings[i], query != NULL);
            if (query)
                CFRelease(query);
        }

        CFArrayRef sizes = (CFArrayRef) @[@"kMDItemFSSize"], order = (CFArrayRef) @[@"kMDItemFSName"];
        MDQueryRef query = MDQueryCreate(NULL, CFSTR("kMDItemFSName == 'no such file ever'"), sizes, order);
        MDQueryBatchingParams b = MDQueryGetBatchingParameters(query);
        printf("batches %zu %zu %zu %zu %zu %zu\n", b.first_max_num, b.first_max_ms, b.progress_max_num, b.progress_max_ms, b.update_max_num, b.update_max_ms);
        b.first_max_num = 7;
        MDQuerySetBatchingParameters(query, b);
        printf("first %zu\n", MDQueryGetBatchingParameters(query).first_max_num);
        printf("%s %s %s\n", flat(MDQueryCopyQueryString(query)).UTF8String, flat(MDQueryCopyValueListAttributes(query)).UTF8String, flat(MDQueryCopySortingAttributes(query)).UTF8String);
        printf("own type %d\n", CFGetTypeID(query) == MDQueryGetTypeID());
        MDQueryRef bare = MDQueryCreate(NULL, CFSTR("a == 1"), NULL, NULL);
        printf("%s %s\n", flat(MDQueryCopyValueListAttributes(bare)).UTF8String, flat(MDQueryCopySortingAttributes(bare)).UTF8String);
        printf("order %d %d\n", MDQuerySetSortOrder(query, order), MDQuerySetSortOrder(query, (CFArrayRef) @[@"other"]));
        printf("flags %d %d\n", MDQuerySetSortOptionFlagsForAttribute(query, CFSTR("kMDItemFSName"), kMDQueryReverseSortOrderFlag),
               MDQuerySetSortOptionFlagsForAttribute(query, CFSTR("other"), 1));
        printf("complete %d, %ld results\n", MDQueryIsGatheringComplete(query), MDQueryGetResultCount(query));
        for (NSString *name in @[(id)kMDQueryProgressNotification, (id)kMDQueryDidFinishNotification, (id)kMDQueryDidUpdateNotification])
            CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), NULL, noted, (CFStringRef)name, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-mdquery-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        MDQuerySetSearchScope(query, (CFArrayRef) @[folder], 0);
        MDQuerySetSearchScope(bare, (CFArrayRef) @[folder], 0);
        printf("run %d\n", MDQueryExecute(query, kMDQuerySynchronous));
        printf("again %d, complete %d\n", MDQueryExecute(query, kMDQuerySynchronous), MDQueryIsGatheringComplete(query));
        printf("run %d\n", MDQueryExecute(bare, 0));
        printf("complete %d\n", MDQueryIsGatheringComplete(bare));
        for (int i = 0; i < 100 && !MDQueryIsGatheringComplete(bare); i++)
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
        printf("complete %d\n", MDQueryIsGatheringComplete(bare));
        MDQueryStop(bare);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];

        const CFStringRef attributes[] = {
            kMDItemAttributeChangeDate,
            kMDItemContentType,
            kMDItemContentTypeTree,
            kMDItemKeywords,
            kMDItemTitle,
            kMDItemAuthors,
            kMDItemEditors,
            kMDItemParticipants,
            kMDItemProjects,
            kMDItemDownloadedDate,
            kMDItemWhereFroms,
            kMDItemComment,
            kMDItemCopyright,
            kMDItemLastUsedDate,
            kMDItemContentCreationDate,
            kMDItemContentModificationDate,
            kMDItemDateAdded,
            kMDItemDurationSeconds,
            kMDItemContactKeywords,
            kMDItemVersion,
            kMDItemPixelHeight,
            kMDItemXMPCredit,
            kMDItemXMPDigitalSourceType,
            kMDItemPixelWidth,
            kMDItemPixelCount,
            kMDItemColorSpace,
            kMDItemBitsPerSample,
            kMDItemFlashOnOff,
            kMDItemFocalLength,
            kMDItemAcquisitionMake,
            kMDItemAcquisitionModel,
            kMDItemISOSpeed,
            kMDItemOrientation,
            kMDItemLayerNames,
            kMDItemWhiteBalance,
            kMDItemAperture,
            kMDItemProfileName,
            kMDItemResolutionWidthDPI,
            kMDItemResolutionHeightDPI,
            kMDItemExposureMode,
            kMDItemExposureTimeSeconds,
            kMDItemEXIFVersion,
            kMDItemCameraOwner,
            kMDItemFocalLength35mm,
            kMDItemLensModel,
            kMDItemEXIFGPSVersion,
            kMDItemAltitude,
            kMDItemLatitude,
            kMDItemLongitude,
            kMDItemSpeed,
            kMDItemTimestamp,
            kMDItemGPSTrack,
            kMDItemImageDirection,
            kMDItemNamedLocation,
            kMDItemGPSStatus,
            kMDItemGPSMeasureMode,
            kMDItemGPSDOP,
            kMDItemGPSMapDatum,
            kMDItemGPSDestLatitude,
            kMDItemGPSDestLongitude,
            kMDItemGPSDestBearing,
            kMDItemGPSDestDistance,
            kMDItemGPSProcessingMethod,
            kMDItemGPSAreaInformation,
            kMDItemGPSDateStamp,
            kMDItemGPSDifferental,
            kMDItemMediaExtensions,
            kMDItemCodecs,
            kMDItemMediaTypes,
            kMDItemStreamable,
            kMDItemTotalBitRate,
            kMDItemVideoBitRate,
            kMDItemAudioBitRate,
            kMDItemDeliveryType,
            kMDItemAlbum,
            kMDItemHasAlphaChannel,
            kMDItemRedEyeOnOff,
            kMDItemMeteringMode,
            kMDItemMaxAperture,
            kMDItemFNumber,
            kMDItemExposureProgram,
            kMDItemExposureTimeString,
            kMDItemHeadline,
            kMDItemInstructions,
            kMDItemCity,
            kMDItemStateOrProvince,
            kMDItemCountry,
            kMDItemFSName,
            kMDItemDisplayName,
            kMDItemPath,
            kMDItemFSSize,
            kMDItemFSCreationDate,
            kMDItemFSContentChangeDate,
            kMDItemFSOwnerUserID,
            kMDItemFSOwnerGroupID,
            kMDItemFSExists,
            kMDItemFSIsReadable,
            kMDItemFSIsWriteable,
            kMDItemFSHasCustomIcon,
            kMDItemFSIsExtensionHidden,
            kMDItemFSIsStationery,
            kMDItemFSInvisible,
            kMDItemFSLabel,
            kMDItemFSNodeCount,
            kMDItemHTMLContent,
            kMDItemTextContent,
            kMDItemAudioSampleRate,
            kMDItemAudioChannelCount,
            kMDItemTempo,
            kMDItemKeySignature,
            kMDItemTimeSignature,
            kMDItemAudioEncodingApplication,
            kMDItemComposer,
            kMDItemLyricist,
            kMDItemAudioTrackNumber,
            kMDItemRecordingDate,
            kMDItemMusicalGenre,
            kMDItemIsGeneralMIDISequence,
            kMDItemRecordingYear,
            kMDItemOrganizations,
            kMDItemLanguages,
            kMDItemRights,
            kMDItemPublishers,
            kMDItemContributors,
            kMDItemCoverage,
            kMDItemSubject,
            kMDItemTheme,
            kMDItemDescription,
            kMDItemIdentifier,
            kMDItemAudiences,
            kMDItemNumberOfPages,
            kMDItemPageWidth,
            kMDItemPageHeight,
            kMDItemSecurityMethod,
            kMDItemCreator,
            kMDItemEncodingApplications,
            kMDItemDueDate,
            kMDItemStarRating,
            kMDItemPhoneNumbers,
            kMDItemEmailAddresses,
            kMDItemInstantMessageAddresses,
            kMDItemKind,
            kMDItemRecipients,
            kMDItemFinderComment,
            kMDItemFonts,
            kMDItemAppleLoopsRootKey,
            kMDItemAppleLoopsKeyFilterType,
            kMDItemAppleLoopsLoopMode,
            kMDItemAppleLoopDescriptors,
            kMDItemMusicalInstrumentCategory,
            kMDItemMusicalInstrumentName,
            kMDItemCFBundleIdentifier,
            kMDItemSupportFileType,
            kMDItemInformation,
            kMDItemDirector,
            kMDItemProducer,
            kMDItemGenre,
            kMDItemPerformers,
            kMDItemOriginalFormat,
            kMDItemOriginalSource,
            kMDItemAuthorEmailAddresses,
            kMDItemRecipientEmailAddresses,
            kMDItemAuthorAddresses,
            kMDItemRecipientAddresses,
            kMDItemURL,
            kMDItemLabelIcon,
            kMDItemLabelID,
            kMDItemLabelKind,
            kMDItemLabelUUID,
            kMDItemIsLikelyJunk,
            kMDItemExecutableArchitectures,
            kMDItemExecutablePlatform,
            kMDItemApplicationCategories,
            kMDItemIsApplicationManaged,
        };
        NSArray *all = (NSArray *)MDSchemaCopyAllAttributes();
        for (size_t i = 0; i < sizeof attributes / sizeof *attributes; i++) {
            NSDictionary *about = (NSDictionary *)MDSchemaCopyMetaAttributesForAttribute(attributes[i]);
            NSString *type = [(id)CFCopyTypeIDDescription([about[(id)kMDAttributeType] unsignedLongValue]) autorelease];
            printf("%s: %s, %s, several %d, %s\n", [(id)attributes[i] UTF8String], flat(MDSchemaCopyDisplayNameForAttribute(attributes[i])).UTF8String,
                   about ? type.UTF8String : "none", [about[(id)kMDAttributeMultiValued] boolValue], [all containsObject:(id)attributes[i]] ? "listed" : "not listed");
        }
        printf("unknown: %s %s\n", flat(MDSchemaCopyDisplayNameForAttribute(CFSTR("zz"))).UTF8String, flat(MDSchemaCopyMetaAttributesForAttribute(CFSTR("zz"))).UTF8String);
        NSDictionary *image = (NSDictionary *)MDSchemaCopyAttributesForContentType(CFSTR("public.image"));
        for (NSString *key in @[(id)kMDAttributeAllValues, (id)kMDAttributeDisplayValues])
            printf("%s: height %d, sample rate %d\n", key.UTF8String, [image[key] containsObject:(id)kMDItemPixelHeight], [image[key] containsObject:(id)kMDItemAudioSampleRate]);
        printf("exporter %s, unknown type %s\n", flat((CFTypeRef)image[(id)kMDExporterAvaliable]).UTF8String, flat(MDSchemaCopyAttributesForContentType(CFSTR("public.zzz"))).UTF8String);

        /* (nothing is made: a new label would stay on the Mac) */
        CFUUIDRef uuid = CFUUIDCreate(NULL);
        printf("label %d %d\n", MDCopyLabelWithUUID(uuid) != NULL, MDLabelCreate(kCFAllocatorNull, CFSTR("no such label"), CFSTR("no.such.kind"), kMDLabelUserDomain) != NULL);
        printf("labels %s %s\n", flat(MDCopyLabelsWithKind(CFSTR("no.such.kind"))).UTF8String, flat(MDCopyLabelsMatchingExpression(CFSTR("kMDLabelDisplayName == 'no such label'"))).UTF8String);
        MDItemRef item = MDItemCreate(NULL, CFSTR("/bin/ls"));
        printf("on a file %s\n", flat(MDItemCopyLabels(item)).UTF8String);
    }
    return 0;
}
