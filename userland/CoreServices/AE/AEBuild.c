/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Descriptors and Apple events made piece by piece (AEStream) and from a format (AEBuild), and compared.
 *
 * A stream has the containers that are open, each in the one before; what is written goes into the last. The first
 * descriptor written is the stream's, later ones beside it are lost, and after the outermost list or record is closed
 * nothing more can be written. A record's items take the key given last, '****' before there is one.
 *
 * A format is, as in AEGizmos:
 *
 *   object := data | type(data) | type{key: object, ...} | {key: object, ...} | [object, ...] | type() | @
 *   data   := number | word or 'word' (four characters) | "text" | @ | @@; and $hex$, which needs a type
 *
 * "@" takes an argument: a descriptor's address without a type, else what the type is in C, and for a type that
 * isn't any a length and an address; "@@" takes a handle. A backslash in a string or word keeps the character after
 * it; in strings no backslash is left, not even one after another, as on macOS.
 */
#include "AE_Finch.h"

#include <ctype.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#pragma mark Streams

struct open_container {
    AEKeyword key; /* in the one it goes into */
    AEDesc desc;
};

struct OpaqueAEStreamRef {
    struct open_container *open;
    long depth, room;
    AEDesc made; /* the outermost, when closed */
    bool any, done;
    AEKeyword key; /* for what is written next */
    bool writing;  /* a descriptor's data */
    AEKeyword written_key;
    DescType type;
    char *data;
    Size size;
};

AEStreamRef
AEStreamOpen(void)
{
    AEStreamRef s = calloc(1, sizeof *s);
    if (s) {
        s->key = '****';
        s->made.descriptorType = typeNull;
    }
    return s;
}

static OSStatus
opened(AEStreamRef s, AEKeyword key, AEDesc desc)
{
    if (s->depth == s->room) {
        long room = s->room ? s->room * 2 : 8;
        struct open_container *more = realloc(s->open, (size_t)room * sizeof *more);
        if (!more) {
            AEDisposeDesc(&desc);
            return memFullErr;
        }
        s->open = more, s->room = room;
    }
    s->open[s->depth++] = (struct open_container){key, desc};
    return noErr;
}

/* Puts a descriptor where the stream is, and disposes of it. */
static OSStatus
placed(AEStreamRef s, AEKeyword key, AEDesc *desc)
{
    OSStatus status = noErr;
    if (s->depth) {
        struct ae_store *in = ae_store(&s->open[s->depth - 1].desc);
        if (in->kind == AE_LIST)
            status = ae_items_append(&in->items, 0, desc);
        else {
            status = ae_items_put(&in->items, key, desc);
            AEDisposeDesc(desc);
        }
    } else if (!s->any) {
        s->made = *desc;
        s->any = true;
    } else {
        AEDisposeDesc(desc);
    }
    *desc = (AEDesc){typeNull, NULL};
    return status;
}

static bool
ready(AEStreamRef s)
{
    return !s->writing && !s->done;
}

static OSStatus
open_desc(AEStreamRef s, AEKeyword key, DescType type)
{
    if (!ready(s))
        return errAEStreamBadNesting;
    if (type == typeAEList || type == typeAERecord)
        return errAEWrongDataType;
    s->writing = true;
    s->written_key = key;
    s->type = type;
    s->data = NULL;
    s->size = 0;
    return noErr;
}

OSStatus AEStreamOpenDesc(AEStreamRef s, DescType type) { return open_desc(s, s->key, type); }
OSStatus AEStreamOpenKeyDesc(AEStreamRef s, AEKeyword key, DescType type) { return open_desc(s, key, type); }

OSStatus
AEStreamWriteData(AEStreamRef s, const void *data, Size length)
{
    if (!s->writing)
        return errAEStreamBadNesting;
    if (length < 1)
        return noErr;
    char *more = realloc(s->data, (size_t)(s->size + length));
    if (!more)
        return memFullErr;
    memcpy(more + s->size, data, (size_t)length);
    s->data = more;
    s->size += length;
    return noErr;
}

OSStatus
AEStreamCloseDesc(AEStreamRef s)
{
    if (!s->writing)
        return errAEStreamBadNesting;
    AEDesc desc = {typeNull, NULL};
    OSStatus status = s->type == typeNull ? noErr : ae_make_data(s->type, s->data, s->size, &desc);
    free(s->data);
    s->data = NULL;
    s->writing = false;
    return status ?: placed(s, s->written_key, &desc);
}

static OSStatus
write_desc(AEStreamRef s, AEKeyword key, DescType type, const void *data, Size length)
{
    OSStatus status = open_desc(s, key, type);
    if (!status)
        status = AEStreamWriteData(s, data, length);
    return status ?: AEStreamCloseDesc(s);
}

OSStatus AEStreamWriteDesc(AEStreamRef s, DescType type, const void *data, Size length) { return write_desc(s, s->key, type, data, length); }
OSStatus
AEStreamWriteKeyDesc(AEStreamRef s, AEKeyword key, DescType type, const void *data, Size length)
{
    return write_desc(s, key, type, data, length);
}

OSStatus
AEStreamWriteAEDesc(AEStreamRef s, const AEDesc *desc)
{
    if (!ready(s))
        return errAEStreamBadNesting;
    AEDesc copy;
    OSStatus status = AEDuplicateDesc(desc, &copy);
    return status ?: placed(s, s->key, &copy);
}

static OSStatus
open_container(AEStreamRef s, DescType type, enum ae_kind kind)
{
    if (!ready(s))
        return errAEStreamBadNesting;
    AEDesc desc;
    OSStatus status = ae_make_container(type, kind, &desc);
    return status ?: opened(s, s->key, desc);
}

static OSStatus
close_container(AEStreamRef s, bool list)
{
    if (s->writing || s->done || !s->depth || (ae_store(&s->open[s->depth - 1].desc)->kind == AE_LIST) != list)
        return errAEStreamBadNesting;
    struct open_container last = s->open[--s->depth];
    if (s->depth)
        return placed(s, last.key, &last.desc);
    AEDisposeDesc(&s->made);
    s->made = last.desc;
    s->any = s->done = true;
    return noErr;
}

OSStatus AEStreamOpenList(AEStreamRef s) { return open_container(s, typeAEList, AE_LIST); }
OSStatus AEStreamCloseList(AEStreamRef s) { return close_container(s, true); }
OSStatus AEStreamOpenRecord(AEStreamRef s, DescType type) { return open_container(s, type, AE_RECORD); }
OSStatus AEStreamCloseRecord(AEStreamRef s) { return close_container(s, false); }

OSStatus
AEStreamSetRecordType(AEStreamRef s, DescType type)
{
    AEDesc *desc = s->depth ? &s->open[s->depth - 1].desc : &s->made;
    struct ae_store *record = ae_store(desc);
    if (!record || (record->kind != AE_RECORD && record->kind != AE_EVENT))
        return errAEStreamBadNesting;
    desc->descriptorType = type;
    return noErr;
}

OSStatus
AEStreamWriteKey(AEStreamRef s, AEKeyword key)
{
    if (s->done)
        return errAEStreamBadNesting;
    *(s->writing ? &s->written_key : &s->key) = key;
    return noErr;
}

OSStatus
AEStreamOptionalParam(AEStreamRef s, AEKeyword key)
{
    struct ae_store *event = s->depth ? ae_store(&s->open[0].desc) : NULL;
    if (!event || event->kind != AE_EVENT)
        return noErr; /* only an event has them */
    struct ae_item *had = ae_find(&event->attrs, keyOptionalKeywordAttr);
    AEDescList list = {typeNull, NULL};
    OSStatus status = had ? AEDuplicateDesc(&had->desc, &list) : AECreateList(NULL, 0, false, &list);
    if (!status)
        status = AEPutPtr(&list, 0, typeKeyword, &key, sizeof key);
    if (!status)
        status = ae_items_put(&event->attrs, keyOptionalKeywordAttr, &list);
    AEDisposeDesc(&list);
    return status;
}

OSStatus
AEStreamClose(AEStreamRef s, AEDesc *desc)
{
    OSStatus status = s->writing || s->depth > 1 ? errAEStreamBadNesting : noErr;
    if (!status && s->depth) /* the outermost closes itself */
        close_container(s, ae_store(&s->open[0].desc)->kind == AE_LIST);
    if (!status && !s->any)
        status = errAEStreamBadNesting;
    if (desc) {
        *desc = status ? (AEDesc){typeNull, NULL} : s->made;
        if (!status)
            s->made = (AEDesc){typeNull, NULL};
    }
    while (s->depth)
        AEDisposeDesc(&s->open[--s->depth].desc);
    AEDisposeDesc(&s->made);
    free(s->open);
    free(s->data);
    free(s);
    return status;
}

/* Takes what the descriptor has: it is null afterwards. */
AEStreamRef
AEStreamOpenEvent(AppleEvent *event)
{
    AEStreamRef s = AEStreamOpen();
    if (!s)
        return NULL;
    struct ae_store *store = ae_store(event);
    if (store && store->kind != AE_DATA)
        opened(s, 0, *event);
    else
        s->made = *event, s->any = true;
    *event = (AppleEvent){typeNull, NULL};
    return s;
}

AEStreamRef
AEStreamCreateEvent(AEEventClass class, AEEventID id, DescType type, const void *data, Size length, SInt16 return_id, SInt32 transaction)
{
    AEAddressDesc target;
    AppleEvent event = {typeNull, NULL};
    if (AECreateDesc(type, data, length, &target))
        return NULL;
    OSStatus status = AECreateAppleEvent(class, id, &target, return_id, transaction, &event);
    AEDisposeDesc(&target);
    return status ? NULL : AEStreamOpenEvent(&event);
}

#pragma mark Formats

enum token { END = 0, BAD = '?', WORD = 'A', NUMBER = '0', STRING = '"', HEX = '$' /* or the character itself */ };

struct reader {
    const char *at;
    AEBuildError *error;
    va_list args;
    AEStreamRef into;
};

union value {
    SInt32 number;
    DescType word;
    const char *text; /* a string's or the hex digits' start */
};

static OSStatus
wrong(struct reader *r, AEBuildErrorCode what)
{
    r->error->fError = what;
    return errAEBuildSyntaxError;
}

/* What is a token by itself. The curly quotes and guillemets of Mac Roman are too, though nothing takes them. */
static const char kSigns[] = "\"\xD2$\xC7:@()[]{},~";

static bool
one_of(char c, const char *set)
{
    return c && strchr(set, c);
}

static bool
starts_word(char c)
{
    return c > 0 && isgraph(c) && !isdigit(c) && !one_of(c, kSigns) && c != '-';
}

/* What comes next, without taking it but for the spaces before it. */
static enum token
peek(struct reader *r)
{
    while (*r->at > 0 && isspace(*r->at))
        r->at++;
    char c = *r->at;
    if (!c)
        return END;
    if (c == '-' || (c > 0 && isdigit(c)))
        return NUMBER;
    if (one_of(c, kSigns))
        return (enum token)c;
    return starts_word(c) ? WORD : BAD;
}

static enum token
bad(struct reader *r, AEBuildErrorCode what)
{
    r->error->fError = what;
    return BAD;
}

static enum token
word(struct reader *r, union value *value)
{
    char four[4] = {' ', ' ', ' ', ' '};
    int n = 0;
    if (*r->at == '\'') {
        for (r->at++; *r->at != '\'';) {
            if (*r->at == '\\')
                r->at++;
            char c = *r->at;
            if (!c) {
                r->at++;
                return bad(r, aeBuildSyntaxMissingQuote);
            }
            r->at++;
            if (n < 4)
                four[n++] = c;
        }
        r->at++;
    } else {
        do {
            if (n < 4)
                four[n++] = *r->at;
            r->at++;
        } while (*r->at > 0 && isgraph(*r->at) && !one_of(*r->at, kSigns));
    }
    value->word = (DescType)(UInt8)four[0] << 24 | (DescType)(UInt8)four[1] << 16 | (DescType)(UInt8)four[2] << 8 | (UInt8)four[3];
    return WORD;
}

static enum token
next(struct reader *r, union value *value)
{
    enum token token = peek(r);
    switch ((int)token) {
    case END: return bad(r, aeBuildSyntaxBadEOF), END;
    case BAD: return bad(r, aeBuildSyntaxBadToken);
    case WORD: return word(r, value);
    case NUMBER: {
        bool minus = *r->at == '-';
        if (minus && !(r->at[1] > 0 && isdigit(r->at[1])))
            return bad(r, aeBuildSyntaxBadNegative);
        UInt32 n = 0;
        for (r->at += minus; *r->at > 0 && isdigit(*r->at); r->at++)
            n = n * 10 + (UInt32)(*r->at - '0');
        value->number = (SInt32)(minus ? -n : n);
        return NUMBER;
    }
    case STRING:
        value->text = ++r->at;
        for (;; r->at++) {
            if (*r->at == '\\' && r->at[1])
                r->at++;
            else if (*r->at == '"')
                break;
            if (!*r->at) {
                r->at++;
                return bad(r, aeBuildSyntaxNoCloseString);
            }
        }
        r->at++;
        return STRING;
    case HEX:
        value->text = ++r->at;
        while (*r->at > 0 && (isxdigit(*r->at) || isspace(*r->at)))
            r->at++;
        if (*r->at != '$') {
            bool ended = !*r->at;
            r->at++;
            return bad(r, ended ? aeBuildSyntaxNoCloseHex : aeBuildSyntaxBadHex);
        }
        r->at++;
        return HEX;
    default: r->at++; return token;
    }
}

/* The text between two quotes; as UTF-16 for the types that are. */
static OSStatus
write_text(struct reader *r, DescType type, const char *text)
{
    Size length = r->at - 1 - text, n = 0;
    char *plain = malloc((size_t)length + 1);
    if (!plain)
        return memFullErr;
    for (Size i = 0; i < length; i++)
        if (text[i] != '\\')
            plain[n++] = text[i];
    OSStatus status;
    if (type == typeUnicodeText || type == typeUTF16ExternalRepresentation) {
        CFStringRef string = CFStringCreateWithBytes(NULL, (const UInt8 *)plain, n, kCFStringEncodingUTF8, false);
        CFIndex count = string ? CFStringGetLength(string) : 0;
        UniChar *wide = malloc((size_t)count * sizeof *wide + 1);
        if (string && wide) {
            CFStringGetCharacters(string, CFRangeMake(0, count), wide);
            status = AEStreamWriteDesc(r->into, type, wide, count * (Size)sizeof *wide);
        } else {
            status = memFullErr;
        }
        free(wide);
        if (string)
            CFRelease(string);
    } else {
        status = AEStreamWriteDesc(r->into, type, plain, n);
    }
    free(plain);
    return status;
}

static OSStatus
write_hex(struct reader *r, DescType type, const char *text)
{
    const char *end = r->at - 1;
    UInt8 *data = malloc((size_t)(end - text) / 2 + 1);
    Size n = 0;
    if (!data)
        return memFullErr;
    bool half = false;
    for (; text < end; text++) {
        if (!isxdigit(*text))
            continue;
        UInt8 digit = (UInt8)(isdigit(*text) ? *text - '0' : tolower(*text) - 'a' + 10);
        if (half)
            data[n - 1] |= digit;
        else
            data[n++] = (UInt8)(digit << 4);
        half = !half;
    }
    OSStatus status = half ? wrong(r, aeBuildSyntaxOddHex) : AEStreamWriteDesc(r->into, type, data, n);
    free(data);
    return status;
}

/* An argument in the parentheses after a type (0: none given). */
static OSStatus
write_argument(struct reader *r, DescType type)
{
    AEStreamRef s = r->into;
    switch (type) {
    case 0: return AEStreamWriteAEDesc(s, va_arg(r->args, const AEDesc *));
    case typeChar: {
        const char *text = va_arg(r->args, const char *);
        return AEStreamWriteDesc(s, type, text, (Size)strlen(text));
    }
    case typeBoolean: {
        UInt8 on = (UInt8)va_arg(r->args, int) != 0;
        return AEStreamWriteDesc(s, type, &on, 1);
    }
    case typeSInt16:
    case typeUInt16: {
        UInt16 n = (UInt16)va_arg(r->args, int);
        return AEStreamWriteDesc(s, type, &n, sizeof n);
    }
    case typeSInt32:
    case typeUInt32:
    case typeEnumerated:
    case typeType: {
        UInt32 n = va_arg(r->args, UInt32);
        return AEStreamWriteDesc(s, type, &n, sizeof n);
    }
    case typeSInt64:
    case typeUInt64: {
        UInt64 n = va_arg(r->args, UInt64);
        return AEStreamWriteDesc(s, type, &n, sizeof n);
    }
    case typeIEEE32BitFloatingPoint: {
        float n = (float)va_arg(r->args, double);
        return AEStreamWriteDesc(s, type, &n, sizeof n);
    }
    case typeIEEE64BitFloatingPoint:
    case 'exte': {
        double n = va_arg(r->args, double);
        return AEStreamWriteDesc(s, type, &n, sizeof n);
    }
    default: {
        Size length = va_arg(r->args, int);
        return AEStreamWriteDesc(s, type, va_arg(r->args, const void *), length);
    }
    }
}

/* What is in the parentheses after a type; the opening one is taken. */
static OSStatus
coerced(struct reader *r, DescType type)
{
    union value value = {0};
    OSStatus status;
    switch ((int)next(r, &value)) {
    case ')': return AEStreamWriteDesc(r->into, type ?: typeNull, NULL, 0);
    case STRING: status = write_text(r, type ?: typeChar, value.text); break;
    case WORD: status = AEStreamWriteDesc(r->into, type ?: typeEnumerated, &value.word, sizeof value.word); break;
    case HEX: status = type ? write_hex(r, type, value.text) : wrong(r, aeBuildSyntaxUncoercedHex); break;
    case NUMBER:
        if (type && type != typeSInt32) {
            AEDesc desc;
            status = AECoercePtr(typeSInt32, &value.number, sizeof value.number, type, &desc);
            if (!status) {
                status = AEStreamWriteAEDesc(r->into, &desc);
                AEDisposeDesc(&desc);
            }
        } else {
            status = AEStreamWriteDesc(r->into, typeSInt32, &value.number, sizeof value.number);
        }
        break;
    case '@':
        if (peek(r) == '@') {
            next(r, &value);
            Handle handle = va_arg(r->args, Handle);
            status = AEStreamWriteDesc(r->into, type ?: typeNull, *handle, GetHandleSize(handle));
        } else {
            status = write_argument(r, type);
        }
        break;
    default: return wrong(r, aeBuildSyntaxBadData);
    }
    if (status)
        return status;
    return next(r, &value) == ')' ? noErr : wrong(r, aeBuildSyntaxNoCloseParen);
}

static OSStatus object(struct reader *r);

static OSStatus
list(struct reader *r)
{
    union value value;
    OSStatus status = AEStreamOpenList(r->into);
    for (bool more = false; !status; more = true) {
        enum token token = peek(r);
        if ((int)token == ']') {
            next(r, &value);
            return AEStreamCloseList(r->into);
        }
        if (token == END || token == BAD || (more && (int)token != ','))
            return wrong(r, aeBuildSyntaxNoCloseBracket);
        if (more)
            next(r, &value);
        status = object(r);
    }
    return status;
}

/* A key and what is under it; the key is read already as `token`. */
static OSStatus
item(struct reader *r, enum token token, AEKeyword key)
{
    union value value;
    if (token != WORD)
        return wrong(r, aeBuildSyntaxNoKey);
    if ((int)next(r, &value) != ':')
        return wrong(r, aeBuildSyntaxNoColon);
    OSStatus status = AEStreamWriteKey(r->into, key);
    return status ?: object(r);
}

static OSStatus
record(struct reader *r, DescType type)
{
    union value value = {0};
    OSStatus status = AEStreamOpenRecord(r->into, type ?: typeAERecord);
    for (bool more = false; !status; more = true) {
        enum token token = next(r, &value);
        if ((int)token == '}')
            return AEStreamCloseRecord(r->into);
        if (token == END || token == BAD || (more && (int)token != ','))
            return wrong(r, aeBuildSyntaxNoCloseBrace);
        if (more)
            token = next(r, &value);
        status = item(r, token, value.word);
    }
    return status;
}

static OSStatus
object(struct reader *r)
{
    union value value = {0};
    DescType type = 0;
    enum token token = next(r, &value);
    if (token == WORD) {
        int after = peek(r);
        if (after != '(' && after != '{' && after != '[')
            return AEStreamWriteDesc(r->into, typeEnumerated, &value.word, sizeof value.word);
        type = value.word;
        token = next(r, &value);
    }
    switch ((int)token) {
    case NUMBER: {
        SInt16 small = (SInt16)value.number;
        return small == value.number ? AEStreamWriteDesc(r->into, typeSInt16, &small, sizeof small)
                                     : AEStreamWriteDesc(r->into, typeSInt32, &value.number, sizeof value.number);
    }
    case STRING: return write_text(r, typeChar, value.text);
    case HEX: return wrong(r, aeBuildSyntaxUncoercedHex);
    case '@': return peek(r) == '@' ? wrong(r, aeBuildSyntaxUncoercedDoubleAt) : AEStreamWriteAEDesc(r->into, va_arg(r->args, const AEDesc *));
    case '(': return coerced(r, type);
    case '{': return record(r, type);
    case '[': return type && type != typeAEList ? wrong(r, aeBuildSyntaxCoercedList) : list(r);
    default: return wrong(r, aeBuildSyntaxBadDesc);
    }
}

OSStatus
vAEBuildDesc(AEDesc *desc, AEBuildError *error, const char *format, va_list args)
{
    AEBuildError unwanted;
    struct reader r = {.at = format, .error = error ?: &unwanted, .into = AEStreamOpen()};
    *r.error = (AEBuildError){0, 0};
    *desc = (AEDesc){typeNull, NULL};
    if (!r.into)
        return memFullErr;
    va_copy(r.args, args);
    OSStatus status = object(&r);
    va_end(r.args);
    if (!status && peek(&r) != END)
        status = wrong(&r, aeBuildSyntaxNoEOF);
    if (status) {
        r.error->fErrorPos = (UInt32)(r.at - format);
        AEStreamClose(r.into, NULL);
        return status;
    }
    return AEStreamClose(r.into, desc);
}

OSStatus
AEBuildDesc(AEDesc *desc, AEBuildError *error, const char *format, ...)
{
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildDesc(desc, error, format, args);
    va_end(args);
    return status;
}

OSStatus
vAEBuildParameters(AppleEvent *event, AEBuildError *error, const char *format, va_list args)
{
    AEBuildError unwanted;
    struct reader r = {.at = format, .error = error ?: &unwanted, .into = AEStreamOpenEvent(event)};
    *r.error = (AEBuildError){0, 0};
    if (!r.into)
        return memFullErr;
    va_copy(r.args, args);
    OSStatus status = noErr;
    for (bool more = false; !status && peek(&r) != END; more = true) {
        union value value = {0};
        enum token token = next(&r, &value);
        if (token == BAD) {
            status = wrong(&r, aeBuildSyntaxNoEOF);
            break;
        }
        if (more) {
            if ((int)token != ',') {
                status = wrong(&r, aeBuildSyntaxNoEOF);
                break;
            }
            token = next(&r, &value);
        }
        bool optional = (int)token == '~';
        if (optional)
            token = next(&r, &value);
        if (optional && token == WORD)
            status = AEStreamOptionalParam(r.into, value.word);
        if (!status)
            status = item(&r, token, value.word);
    }
    va_end(r.args);
    if (status) {
        r.error->fErrorPos = (UInt32)(r.at - format);
        AEStreamClose(r.into, NULL);
        return status;
    }
    return AEStreamClose(r.into, event);
}

OSStatus
AEBuildParameters(AppleEvent *event, AEBuildError *error, const char *format, ...)
{
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildParameters(event, error, format, args);
    va_end(args);
    return status;
}

OSStatus
vAEBuildAppleEvent(AEEventClass class, AEEventID id, DescType type, const void *address, Size length, SInt16 return_id, SInt32 transaction,
                   AppleEvent *event, AEBuildError *error, const char *format, va_list args)
{
    AEAddressDesc target;
    *event = (AppleEvent){typeNull, NULL};
    OSStatus status = AECreateDesc(type, address, length, &target);
    if (status)
        return status;
    status = AECreateAppleEvent(class, id, &target, return_id, transaction, event);
    AEDisposeDesc(&target);
    return status ?: vAEBuildParameters(event, error, format, args);
}

OSStatus
AEBuildAppleEvent(AEEventClass class, AEEventID id, DescType type, const void *address, Size length, SInt16 return_id, SInt32 transaction,
                  AppleEvent *event, AEBuildError *error, const char *format, ...)
{
    va_list args;
    va_start(args, format);
    OSStatus status = vAEBuildAppleEvent(class, id, type, address, length, return_id, transaction, event, error, format, args);
    va_end(args);
    return status;
}

#pragma mark Comparing

static bool same(const AEDesc *a, const AEDesc *b);

static bool
same_items(const struct ae_items *a, const struct ae_items *b, bool keys)
{
    if (a->count != b->count)
        return false;
    for (long i = 0; i < a->count; i++) {
        struct ae_item *other = keys ? ae_find((struct ae_items *)b, a->v[i].key) : &b->v[i];
        if (!other || !same(&a->v[i].desc, &other->desc))
            return false;
    }
    return true;
}

static bool
same(const AEDesc *a, const AEDesc *b)
{
    if (a->descriptorType != b->descriptorType)
        return false;
    struct ae_store *x = ae_store(a), *y = ae_store(b);
    if (!x || !y)
        return x == y;
    if (x->kind != y->kind)
        return false;
    if (x->kind != AE_DATA)
        return same_items(&x->items, &y->items, x->kind != AE_LIST) && same_items(&x->attrs, &y->attrs, true);
    Size n, m;
    const void *p = ae_bytes(a, &n), *q = ae_bytes(b, &m);
    return n == m && (!n || !memcmp(p, q, (size_t)n));
}

OSStatus
AECompareDesc(const AEDesc *a, const AEDesc *b, Boolean *result)
{
    if (!a || !b || !result)
        return paramErr;
    *result = same(a, b);
    return noErr;
}
