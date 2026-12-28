/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-speech-synthesis-test: the Speech Synthesis Manager as far as it goes without a voice, and without a sound.
 */
#include <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
#include <stdio.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wnonnull"
#pragma clang diagnostic ignored "-Wunused-parameter"

#define SHOW(call) printf(#call ": %d\n", (int)(call))

static void word(SpeechChannel channel, SRefCon context, unsigned long position, UInt16 length) { printf("word %s %lu %d\n", (char *)context, position, length); }
static void done(SpeechChannel channel, SRefCon context) { printf("done %s\n", (char *)context); }

int main(void)
{
    Dl_info info;
    dladdr((const void *)CountVoices, &info);
    printf("%s\n", info.dli_fname);

    NumVersion version = SpeechManagerVersion();
    printf("version %d.%d\n", version.majorRev, version.minorAndBugRev);
    VoiceSpec voice = {1, 2};
    SHOW(MakeVoiceSpec('abcd', 'efgh', &voice));
    printf("%x %x\n", (unsigned)voice.creator, (unsigned)voice.id);
    SHOW(MakeVoiceSpec('abcd', 'efgh', NULL));
    SInt16 count = -1;
    SHOW(CountVoices(&count));
    printf("counted: %d\n", count >= 0);
    SHOW(CountVoices(NULL));
    SHOW(GetIndVoice(0, &voice));
    SHOW(GetIndVoice(-1, &voice));
    SHOW(GetIndVoice(9999, &voice));
    /* a voice nobody has */
    voice = (VoiceSpec){'zzzz', 77};
    VoiceDescription description;
    SHOW(GetVoiceDescription(&voice, &description, sizeof description));
    SHOW(GetVoiceInfo(&voice, soVoiceDescription, &description));
    SpeechChannel channel = NULL;
    SHOW(NewSpeechChannel(&voice, &channel));
    printf("made: %d\n", channel != NULL);
    SHOW(SpeechBusy());

    /* no channel */
    Fixed fixed = 0;
    long size = 0;
    CFTypeRef object = NULL;
    CFStringRef phonemes = NULL;
    SHOW(DisposeSpeechChannel(NULL));
    SHOW(StopSpeech(NULL));
    SHOW(StopSpeechAt(NULL, kImmediate));
    SHOW(PauseSpeechAt(NULL, kImmediate));
    SHOW(ContinueSpeech(NULL));
    SHOW(SetSpeechRate(NULL, 0x10000));
    SHOW(GetSpeechRate(NULL, &fixed));
    SHOW(SetSpeechPitch(NULL, 0x10000));
    SHOW(GetSpeechPitch(NULL, &fixed));
    SHOW(SetSpeechInfo(NULL, soRate, &fixed));
    SHOW(GetSpeechInfo(NULL, soRate, &fixed));
    SHOW(TextToPhonemes(NULL, "hi", 2, NULL, &size));
    SHOW(UseDictionary(NULL, NULL));
    SHOW(SpeakText(NULL, "", 0));
    SHOW(SpeakBuffer(NULL, "", 0, 0));
    SHOW(SpeakCFString(NULL, CFSTR(""), NULL));
    SHOW(UseSpeechDictionary(NULL, NULL));
    SHOW(CopyPhonemesFromText(NULL, CFSTR("hi"), &phonemes));
    SHOW(CopySpeechProperty(NULL, kSpeechRateProperty, &object));
    SHOW(SetSpeechProperty(NULL, kSpeechRateProperty, NULL));

    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, CFSTR("/nonexistent/x.SpeechSynthesizer"), kCFURLPOSIXPathStyle, true);
    SHOW(SpeechSynthesisRegisterModuleURL(url));
    SHOW(SpeechSynthesisUnregisterModuleURL(url));
    CFRelease(url);

    SpeechWordUPP words = NewSpeechWordUPP(word);
    InvokeSpeechWordUPP(NULL, (SRefCon)"context", 3, 4, words);
    DisposeSpeechWordUPP(words);
    SpeechDoneUPP ends = NewSpeechDoneUPP(done);
    InvokeSpeechDoneUPP(NULL, (SRefCon)"context", ends);
    DisposeSpeechDoneUPP(ends);

    const struct { const char *name; CFStringRef value; } constants[] = {
#define NAMED(name) {#name, name}
        NAMED(kSpeechStatusProperty),
        NAMED(kSpeechErrorsProperty),
        NAMED(kSpeechInputModeProperty),
        NAMED(kSpeechCharacterModeProperty),
        NAMED(kSpeechNumberModeProperty),
        NAMED(kSpeechRateProperty),
        NAMED(kSpeechPitchBaseProperty),
        NAMED(kSpeechPitchModProperty),
        NAMED(kSpeechVolumeProperty),
        NAMED(kSpeechSynthesizerInfoProperty),
        NAMED(kSpeechRecentSyncProperty),
        NAMED(kSpeechPhonemeSymbolsProperty),
        NAMED(kSpeechCurrentVoiceProperty),
        NAMED(kSpeechCommandDelimiterProperty),
        NAMED(kSpeechResetProperty),
        NAMED(kSpeechOutputToFileURLProperty),
        NAMED(kSpeechOutputToExtAudioFileProperty),
        NAMED(kSpeechOutputToAudioDeviceProperty),
        NAMED(kSpeechOutputToFileDescriptorProperty),
        NAMED(kSpeechAudioOutputFormatProperty),
        NAMED(kSpeechOutputChannelMapProperty),
        NAMED(kSpeechRefConProperty),
        NAMED(kSpeechTextDoneCallBack),
        NAMED(kSpeechSpeechDoneCallBack),
        NAMED(kSpeechSyncCallBack),
        NAMED(kSpeechPhonemeCallBack),
        NAMED(kSpeechErrorCFCallBack),
        NAMED(kSpeechWordCFCallBack),
        NAMED(kSpeechPhonemeOptionsProperty),
        NAMED(kSpeechAudioUnitProperty),
        NAMED(kSpeechAudioGraphProperty),
        NAMED(kSpeechSynthExtensionProperty),
        NAMED(kSpeechModeText),
        NAMED(kSpeechModePhoneme),
        NAMED(kSpeechModeTune),
        NAMED(kSpeechModeNormal),
        NAMED(kSpeechModeLiteral),
        NAMED(kSpeechNoEndingProsody),
        NAMED(kSpeechNoSpeechInterrupt),
        NAMED(kSpeechPreflightThenPause),
        NAMED(kSpeechStatusOutputBusy),
        NAMED(kSpeechStatusOutputPaused),
        NAMED(kSpeechStatusNumberOfCharactersLeft),
        NAMED(kSpeechStatusPhonemeCode),
        NAMED(kSpeechErrorCount),
        NAMED(kSpeechErrorOldest),
        NAMED(kSpeechErrorOldestCharacterOffset),
        NAMED(kSpeechErrorNewest),
        NAMED(kSpeechErrorNewestCharacterOffset),
        NAMED(kSpeechSynthesizerInfoIdentifier),
        NAMED(kSpeechSynthesizerInfoManufacturer),
        NAMED(kSpeechSynthesizerInfoVersion),
        NAMED(kSpeechPhonemeInfoOpcode),
        NAMED(kSpeechPhonemeInfoSymbol),
        NAMED(kSpeechPhonemeInfoExample),
        NAMED(kSpeechPhonemeInfoHiliteStart),
        NAMED(kSpeechPhonemeInfoHiliteEnd),
        NAMED(kSpeechVoiceCreator),
        NAMED(kSpeechVoiceID),
        NAMED(kSpeechCommandPrefix),
        NAMED(kSpeechCommandSuffix),
        NAMED(kSpeechDictionaryLocaleIdentifier),
        NAMED(kSpeechDictionaryModificationDate),
        NAMED(kSpeechDictionaryPronunciations),
        NAMED(kSpeechDictionaryAbbreviations),
        NAMED(kSpeechDictionaryEntrySpelling),
        NAMED(kSpeechDictionaryEntryPhonemes),
        NAMED(kSpeechErrorCallbackSpokenString),
        NAMED(kSpeechErrorCallbackCharacterOffset),
    };
    for (size_t i = 0; i < sizeof constants / sizeof *constants; i++) {
        char text[100];
        CFStringGetCString(constants[i].value, text, sizeof text, kCFStringEncodingUTF8);
        printf("%s = %s\n", constants[i].name, text);
    }
    return 0;
}
