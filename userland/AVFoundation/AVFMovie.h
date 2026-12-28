/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's QuickTime and ISO base media file reader (AVFMovie.m): the movie and its
 * tracks as the file describes them, each track's samples (where they are, how big,
 * when, which are sync samples), its edits and format descriptions, and the user data
 * and metadata the movie and tracks carry. AVAsset and its kin are built on it.
 */
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreGraphics/CoreGraphics.h>

typedef struct {
    uint64_t offset;
    uint32_t size;
    uint32_t duration;     /* media timescale */
    int64_t decodeTime;    /* media timescale */
    int32_t compositionOffset;
    uint32_t description;  /* index into formatDescriptions */
    uint64_t chunkOffset;
    uint64_t chunkLength;
    uint32_t chunkIndex;
    uint32_t chunkSampleIndex;
    uint32_t chunkSampleCount;
    bool chunkHasUniformSampleSizes;
    bool sync;
    uint8_t dependency;    /* the sample dependency table's byte (dependsOn, isDependedOn, hasRedundancy), or 0 */
    uint16_t file;         /* 0: the movie's own data; else 1 + the index in the track's files */
} AVFSample;

/* Samples all alike, one after another (a sound file's frames): too many to list. */
typedef struct {
    uint64_t offset;
    uint32_t size, duration, perChunk;
} AVFRun;

/* Another file that a track's samples are in. */
@interface AVFMediaFile : NSObject {
@public
    NSURL *url;            /* nil: one that can't be found (an alias, or not a file) */
    NSString *location;    /* what a header is to say, when that isn't the URL */
}
+ (instancetype)fileWithURL:(NSURL *)url;
/* The file's bytes, if there are as many (it may be one that is being written). */
- (NSData *)dataReaching:(uint64_t)end;
@end

typedef struct {
    int64_t duration;      /* movie timescale */
    int64_t mediaTime;     /* media timescale; -1: empty */
    double rate;
} AVFEdit;

/* A piece of user data or metadata: a QuickTime user-data text, an 'mdta' key, an
   iTunes item. */
@interface AVFMetadataEntry : NSObject {
@public
    NSString *keySpace;    /* "udta", "uiso", "mdta", "itsk" */
    id key;                /* NSNumber of the four-character code, or an NSString key */
    id value;              /* NSString, NSData, NSNumber */
    NSString *dataType;    /* a CoreMedia metadata base data type, or nil */
    NSString *language;    /* an ISO 639 code or locale identifier, or nil */
    NSDictionary *extra;   /* its extra attributes, or nil */
}
@end

@interface AVFTrack : NSObject {
@public
    uint32_t trackID;
    FourCharCode handler;  /* 'vide', 'soun', 'text', 'sbtl', 'clcp', 'tmcd', 'meta' */
    uint32_t flags;
    uint32_t timescale;
    uint64_t mediaDuration;
    uint64_t duration;     /* movie timescale */
    int16_t layer, alternateGroup;
    float volume;
    CGAffineTransform matrix;
    CGSize dimensions;
    NSString *language, *extendedLanguage;
    NSMutableArray *formatDescriptions; /* CMFormatDescriptionRef */
    NSMutableArray *storedDescriptions; /* the sample entries they were read from (NSData), or NSNull */
    NSData *mediaHeader;   /* 'gmhd', 'nmhd' or another, for media that is neither pictures nor sound */
    NSURL *url;            /* where the movie's own data is, or nil */
    NSMutableArray<AVFMediaFile *> *files;
    CGSize cleanAperture, productionAperture, encodedPixels; /* 'tapt', or zero */
    AVFSample *samples;    /* NULL in a track of a run: AVFSampleAt reads both */
    AVFRun run;
    size_t sampleCount;
    size_t sampleRoom;     /* (a movie that is edited: how many fit) */
    uint32_t lastChunk;
    NSMutableArray<NSData *> *oldSamples; /* outgrown, and maybe still being read */
    uint64_t totalBytes;
    BOOL hasDependencies;  /* the samples' dependencies are in the file */
    int rolls;             /* and how many packets its decoder needs to start; 0: it isn't */
    int64_t validStart, validFrames; /* of an Ogg file read whole: what its decoded sound is still cut to */
    BOOL soundFile, readsWhole, endsEmpty; /* of a sound file (AVFSoundFile.m) or Scenarist's: reading isn't cut to the edit; ends in an empty marker */
    float dataRate;        /* what a stream's first frame says; else 0 */
    BOOL gapless;          /* its edit is iTunes' note of the frames an encoder added */
    uint32_t implied;      /* or what an AAC encoder is known to add: this many frames */
    int64_t skipped, hidden; /* an edit counted from after those is read this much later, and is this much longer, than it's said to be */
    AVFEdit *edits;
    size_t editCount;
    CMTime grown;          /* how long the last edit (or the track, without any) lasts with the movie's fragments; else invalid */
    CMTime grownMedia;     /* and the same in the media's scale */
    NSMutableArray<AVFMetadataEntry *> *userData, *metadata;
    BOOL hasUserData;      /* there is a box of user data, perhaps with nothing in it */
    BOOL unknownSound;     /* described as only QuickTime files may: the track is left out */
    NSMutableArray<NSString *> *trackAssociationTypes;
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *trackReferences;
    BOOL selfContained;
}
@end

@interface AVFMovie : NSObject {
@public
    NSData *data;
    FourCharCode majorBrand;
    BOOL quickTime;        /* QuickTime ('qt  ' or no 'ftyp') rather than ISO */
    uint32_t nextTrackID;  /* 'mvhd' reservation used by AVAsset's ID picker */
    uint32_t timescale;
    uint64_t duration;
    uint64_t creationTime; /* seconds since 1904 */
    double rate;
    float volume;
    CGAffineTransform matrix;
    NSMutableArray<AVFTrack *> *tracks;
    NSMutableArray<AVFMetadataEntry *> *userData, *metadata;
    BOOL hasUserData;      /* there is a box of user data, perhaps with nothing in it */
    BOOL soundFile;        /* not a movie: a file of sound (AVFSoundFile.m) */
    BOOL tagged;           /* which has an ID3 tag */
    BOOL precise;          /* and its times are exact */
    BOOL takesFragments;   /* it says there may be some ('mvex') */
    uint32_t fragments;    /* and how many were read */
    CMTime grown;          /* how long it lasts with them; else invalid */
    CMTime durationHint;   /* what it says it will last ('mehd'); else invalid */
}
- (CMTime)lasts;
/* Read from the file's bytes; nil, with *error, if they aren't a movie. */
+ (instancetype)movieWithData:(NSData *)data error:(NSError **)error;
/* From a file, whose references to others may be relative to it. */
+ (instancetype)movieWithData:(NSData *)data URL:(NSURL *)url error:(NSError **)error;
@end

@interface AVFMovie (SoundFile)
+ (instancetype)movieWithSoundFile:(NSData *)data URL:(NSURL *)url precise:(BOOL)precise error:(NSError **)error;
/* One that isn't in a file: its bytes, and the extension its kind of file has. */
+ (instancetype)movieWithSoundFile:(NSData *)data URL:(NSURL *)url extension:(NSString *)extension precise:(BOOL)precise error:(NSError **)error;
@end
/* What an AAC encoder adds before the sound: 0 for a format that isn't AAC. */
uint32_t AVFAACPriming(FourCharCode format);
/* Whether files with an extension are read as sound files (whatever they hold). */
BOOL AVFIsSoundFileExtension(NSString *extension);

AVFSample AVFSampleAt(const AVFTrack *track, size_t index);

/* A 'ftyp' and 'moov' for a movie (AVFMovieHeader.m), for a file at a URL (nil: for none, so that
   everything is a reference). ISO movies can't refer to other files. nil: it can't be written. */
NSData *AVFMovieHeader(AVFMovie *movie, NSURL *destination, BOOL quickTime, NSArray<NSData *> *metadata,
                       NSArray<NSData *> *(^trackMetadata)(AVFTrack *));
/* Whether MPEG-4 files can hold a movie's formats. */
BOOL AVFMovieFitsMPEG4(AVFMovie *movie);
BOOL AVFSameFile(NSURL *a, NSURL *b);

/* The data that holds some bytes from a sample on: the movie's own or another file's; nil if there
   aren't that many. */
NSData *AVFDataOfSample(const AVFTrack *track, const AVFSample *sample, uint64_t bytes, NSData *own);

/* A four-character code as AVFoundation's identifiers write it ("%A9nam"). */
NSString *AVFKeyString(FourCharCode key);
