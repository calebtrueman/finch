/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SpeechSynthesis.framework (the Speech Synthesis Manager) without a synthesizer: Finch has no speech engine.
 *
 * So there are no voices, and no channel can be made. A voice asked for by name isn't found, as on macOS when it isn't
 * installed; the default one fails for want of a synthesizer. Every call on a channel says paramErr, which is macOS's
 * answer for one that doesn't exist. Nothing pretends to have spoken.
 */
#include <ApplicationServices/ApplicationServices.h>

#pragma mark - Voices

NumVersion
SpeechManagerVersion(void)
{
    return (NumVersion){0}; /* as macOS's */
}

OSErr
MakeVoiceSpec(OSType creator, OSType id, VoiceSpec *voice)
{
    if (!voice)
        return paramErr;
    *voice = (VoiceSpec){creator, id};
    return noErr;
}

OSErr
CountVoices(SInt16 *count)
{
    if (!count)
        return paramErr;
    *count = 0;
    return noErr;
}

OSErr GetIndVoice(SInt16 index, VoiceSpec *voice) { return paramErr; }
OSErr GetVoiceDescription(const VoiceSpec *voice, VoiceDescription *info, long length) { return paramErr; }
OSErr GetVoiceInfo(const VoiceSpec *voice, OSType selector, void *info) { return paramErr; }

#pragma mark - Channels

OSErr
NewSpeechChannel(VoiceSpec *voice, SpeechChannel *channel)
{
    if (!channel)
        return paramErr;
    *channel = NULL;
    return voice ? voiceNotFound : noSynthFound;
}

OSErr SpeakString(ConstStr255Param text) { return noSynthFound; }
SInt16 SpeechBusy(void) { return 0; }
SInt16 SpeechBusySystemWide(void) { return 0; }

OSErr DisposeSpeechChannel(SpeechChannel channel) { return paramErr; }
OSErr SpeakText(SpeechChannel channel, const void *text, unsigned long length) { return paramErr; }
OSErr SpeakBuffer(SpeechChannel channel, const void *text, unsigned long length, SInt32 flags) { return paramErr; }
OSErr StopSpeech(SpeechChannel channel) { return paramErr; }
OSErr StopSpeechAt(SpeechChannel channel, SInt32 where) { return paramErr; }
OSErr PauseSpeechAt(SpeechChannel channel, SInt32 where) { return paramErr; }
OSErr ContinueSpeech(SpeechChannel channel) { return paramErr; }
OSErr SetSpeechRate(SpeechChannel channel, Fixed rate) { return paramErr; }
OSErr GetSpeechRate(SpeechChannel channel, Fixed *rate) { return paramErr; }
OSErr SetSpeechPitch(SpeechChannel channel, Fixed pitch) { return paramErr; }
OSErr GetSpeechPitch(SpeechChannel channel, Fixed *pitch) { return paramErr; }
OSErr SetSpeechInfo(SpeechChannel channel, OSType selector, const void *info) { return paramErr; }
OSErr GetSpeechInfo(SpeechChannel channel, OSType selector, void *info) { return paramErr; }
OSErr TextToPhonemes(SpeechChannel channel, const void *text, unsigned long length, Handle phonemes, long *size) { return paramErr; }
OSErr UseDictionary(SpeechChannel channel, Handle dictionary) { return paramErr; }
OSErr SpeakCFString(SpeechChannel channel, CFStringRef text, CFDictionaryRef options) { return paramErr; }
OSErr UseSpeechDictionary(SpeechChannel channel, CFDictionaryRef dictionary) { return paramErr; }
OSErr CopyPhonemesFromText(SpeechChannel channel, CFStringRef text, CFStringRef *phonemes) { return paramErr; }
OSErr CopySpeechProperty(SpeechChannel channel, CFStringRef property, CFTypeRef *object) { return paramErr; }
OSErr SetSpeechProperty(SpeechChannel channel, CFStringRef property, CFTypeRef object) { return paramErr; }

#pragma mark - Synthesizers

OSErr SpeechSynthesisRegisterModuleURL(CFURLRef url) { return synthOpenFailed; }
OSErr SpeechSynthesisUnregisterModuleURL(CFURLRef url) { return noSynthFound; }

#pragma mark - Callbacks

#undef NewSpeechTextDoneUPP
#undef DisposeSpeechTextDoneUPP
#undef InvokeSpeechTextDoneUPP
#undef NewSpeechDoneUPP
#undef DisposeSpeechDoneUPP
#undef InvokeSpeechDoneUPP
#undef NewSpeechSyncUPP
#undef DisposeSpeechSyncUPP
#undef InvokeSpeechSyncUPP
#undef NewSpeechErrorUPP
#undef DisposeSpeechErrorUPP
#undef InvokeSpeechErrorUPP
#undef NewSpeechPhonemeUPP
#undef DisposeSpeechPhonemeUPP
#undef InvokeSpeechPhonemeUPP
#undef NewSpeechWordUPP
#undef DisposeSpeechWordUPP
#undef InvokeSpeechWordUPP

SpeechTextDoneUPP NewSpeechTextDoneUPP(SpeechTextDoneProcPtr routine) { return routine; }
void DisposeSpeechTextDoneUPP(SpeechTextDoneUPP routine) {}
void InvokeSpeechTextDoneUPP(SpeechChannel channel, SRefCon context, const void **next, unsigned long *length, SInt32 *flags, SpeechTextDoneUPP routine) { routine(channel, context, next, length, flags); }
SpeechDoneUPP NewSpeechDoneUPP(SpeechDoneProcPtr routine) { return routine; }
void DisposeSpeechDoneUPP(SpeechDoneUPP routine) {}
void InvokeSpeechDoneUPP(SpeechChannel channel, SRefCon context, SpeechDoneUPP routine) { routine(channel, context); }
SpeechSyncUPP NewSpeechSyncUPP(SpeechSyncProcPtr routine) { return routine; }
void DisposeSpeechSyncUPP(SpeechSyncUPP routine) {}
void InvokeSpeechSyncUPP(SpeechChannel channel, SRefCon context, OSType message, SpeechSyncUPP routine) { routine(channel, context, message); }
SpeechErrorUPP NewSpeechErrorUPP(SpeechErrorProcPtr routine) { return routine; }
void DisposeSpeechErrorUPP(SpeechErrorUPP routine) {}
void InvokeSpeechErrorUPP(SpeechChannel channel, SRefCon context, OSErr error, long position, SpeechErrorUPP routine) { routine(channel, context, error, position); }
SpeechPhonemeUPP NewSpeechPhonemeUPP(SpeechPhonemeProcPtr routine) { return routine; }
void DisposeSpeechPhonemeUPP(SpeechPhonemeUPP routine) {}
void InvokeSpeechPhonemeUPP(SpeechChannel channel, SRefCon context, SInt16 opcode, SpeechPhonemeUPP routine) { routine(channel, context, opcode); }
SpeechWordUPP NewSpeechWordUPP(SpeechWordProcPtr routine) { return routine; }
void DisposeSpeechWordUPP(SpeechWordUPP routine) {}
void InvokeSpeechWordUPP(SpeechChannel channel, SRefCon context, unsigned long position, UInt16 length, SpeechWordUPP routine) { routine(channel, context, position, length); }

#pragma mark - Constants

const CFStringRef kSpeechStatusProperty = CFSTR("stat");
const CFStringRef kSpeechErrorsProperty = CFSTR("erro");
const CFStringRef kSpeechInputModeProperty = CFSTR("inpt");
const CFStringRef kSpeechCharacterModeProperty = CFSTR("char");
const CFStringRef kSpeechNumberModeProperty = CFSTR("nmbr");
const CFStringRef kSpeechRateProperty = CFSTR("rate");
const CFStringRef kSpeechPitchBaseProperty = CFSTR("pbas");
const CFStringRef kSpeechPitchModProperty = CFSTR("pmod");
const CFStringRef kSpeechVolumeProperty = CFSTR("volm");
const CFStringRef kSpeechSynthesizerInfoProperty = CFSTR("vers");
const CFStringRef kSpeechRecentSyncProperty = CFSTR("sync");
const CFStringRef kSpeechPhonemeSymbolsProperty = CFSTR("phsy");
const CFStringRef kSpeechCurrentVoiceProperty = CFSTR("cvox");
const CFStringRef kSpeechCommandDelimiterProperty = CFSTR("dlim");
const CFStringRef kSpeechResetProperty = CFSTR("rset");
const CFStringRef kSpeechOutputToFileURLProperty = CFSTR("opaf");
const CFStringRef kSpeechOutputToExtAudioFileProperty = CFSTR("opax");
const CFStringRef kSpeechOutputToAudioDeviceProperty = CFSTR("opad");
const CFStringRef kSpeechOutputToFileDescriptorProperty = CFSTR("opfd");
const CFStringRef kSpeechAudioOutputFormatProperty = CFSTR("asbd");
const CFStringRef kSpeechOutputChannelMapProperty = CFSTR("chnm");
const CFStringRef kSpeechRefConProperty = CFSTR("refc");
const CFStringRef kSpeechTextDoneCallBack = CFSTR("tdcb");
const CFStringRef kSpeechSpeechDoneCallBack = CFSTR("sdcb");
const CFStringRef kSpeechSyncCallBack = CFSTR("sycb");
const CFStringRef kSpeechPhonemeCallBack = CFSTR("phcb");
const CFStringRef kSpeechErrorCFCallBack = CFSTR("eccb");
const CFStringRef kSpeechWordCFCallBack = CFSTR("wccb");
const CFStringRef kSpeechPhonemeOptionsProperty = CFSTR("popt");
const CFStringRef kSpeechAudioUnitProperty = CFSTR("aunt");
const CFStringRef kSpeechAudioGraphProperty = CFSTR("augr");
const CFStringRef kSpeechSynthExtensionProperty = CFSTR("xtnd");
const CFStringRef kSpeechModeText = CFSTR("TEXT");
const CFStringRef kSpeechModePhoneme = CFSTR("PHON");
const CFStringRef kSpeechModeTune = CFSTR("TUNE");
const CFStringRef kSpeechModeNormal = CFSTR("NORM");
const CFStringRef kSpeechModeLiteral = CFSTR("LTRL");
const CFStringRef kSpeechNoEndingProsody = CFSTR("NoEndingProsody");
const CFStringRef kSpeechNoSpeechInterrupt = CFSTR("NoSpeechInterrupt");
const CFStringRef kSpeechPreflightThenPause = CFSTR("PreflightThenPause");
const CFStringRef kSpeechStatusOutputBusy = CFSTR("OutputBusy");
const CFStringRef kSpeechStatusOutputPaused = CFSTR("OutputPaused");
const CFStringRef kSpeechStatusNumberOfCharactersLeft = CFSTR("NumberOfCharactersLeft");
const CFStringRef kSpeechStatusPhonemeCode = CFSTR("PhonemeCode");
const CFStringRef kSpeechErrorCount = CFSTR("Count");
const CFStringRef kSpeechErrorOldest = CFSTR("OldestCode");
const CFStringRef kSpeechErrorOldestCharacterOffset = CFSTR("OldestCharacterOffset");
const CFStringRef kSpeechErrorNewest = CFSTR("NewestCode");
const CFStringRef kSpeechErrorNewestCharacterOffset = CFSTR("NewestCharacterOffset");
const CFStringRef kSpeechSynthesizerInfoIdentifier = CFSTR("Identifier");
const CFStringRef kSpeechSynthesizerInfoManufacturer = CFSTR("Manufacturer");
const CFStringRef kSpeechSynthesizerInfoVersion = CFSTR("Version");
const CFStringRef kSpeechPhonemeInfoOpcode = CFSTR("Opcode");
const CFStringRef kSpeechPhonemeInfoSymbol = CFSTR("Symbol");
const CFStringRef kSpeechPhonemeInfoExample = CFSTR("Example");
const CFStringRef kSpeechPhonemeInfoHiliteStart = CFSTR("HiliteStart");
const CFStringRef kSpeechPhonemeInfoHiliteEnd = CFSTR("HiliteEnd");
const CFStringRef kSpeechVoiceCreator = CFSTR("Creator");
const CFStringRef kSpeechVoiceID = CFSTR("ID");
const CFStringRef kSpeechCommandPrefix = CFSTR("Prefix");
const CFStringRef kSpeechCommandSuffix = CFSTR("Suffix");
const CFStringRef kSpeechDictionaryLocaleIdentifier = CFSTR("LocaleIdentifier");
const CFStringRef kSpeechDictionaryModificationDate = CFSTR("ModificationDate");
const CFStringRef kSpeechDictionaryPronunciations = CFSTR("Pronunciations");
const CFStringRef kSpeechDictionaryAbbreviations = CFSTR("Abbreviations");
const CFStringRef kSpeechDictionaryEntrySpelling = CFSTR("Spelling");
const CFStringRef kSpeechDictionaryEntryPhonemes = CFSTR("Phonemes");
const CFStringRef kSpeechErrorCallbackSpokenString = CFSTR("SpokenString");
const CFStringRef kSpeechErrorCallbackCharacterOffset = CFSTR("CharacterOffset");
