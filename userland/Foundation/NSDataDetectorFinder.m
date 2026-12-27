/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Dates, postal addresses and flights in text, for NSDataDetector and for
 * DataDetection.framework, which both go through +_finchFind:types:now:timeZone:.
 *
 * Apple's detector is a set of trained grammars. This one is written out by hand from what
 * Apple's finds in some two thousand short texts (userland/tests/data-detection-test.swift has
 * the ones that are compared): dates and times as English writes them, and in figures in the
 * order of the user's locale; addresses with North American, British and Australian
 * localities, and streets written the French, German, Italian and Spanish way; flights by
 * airline code or name. Words of other languages for days and months aren't known.
 *
 * Everything is a small matcher over the text's characters that says where it ends, or 0.
 */
#import "Foundation_Finch.h"
#include <ctype.h>

typedef struct {
    const unichar *s; /* as written */
    const unichar *l; /* lower case, with plain apostrophes */
    NSInteger n;
} Text;

/* MARK: - Characters and words */

static BOOL
letter(unichar c)
{
    return c < 0x80 ? isalpha(c) != 0 : (c >= 0xc0 && c < 0x2000 && c != 0xd7 && c != 0xf7) || c >= 0x3040;
}
static BOOL digit(unichar c) { return c >= '0' && c <= '9'; }
static BOOL wordly(unichar c) { return letter(c) || digit(c) || c == '_'; }
static BOOL upper(unichar c) { return c < 0x80 ? isupper(c) != 0 : (c >= 0xc0 && c <= 0xde && c != 0xd7); }
static unichar at(const Text *t, NSInteger i) { return i >= 0 && i < t->n ? t->s[i] : 0; }
static unichar low(const Text *t, NSInteger i) { return i >= 0 && i < t->n ? t->l[i] : 0; }
static BOOL ends(const Text *t, NSInteger i) { return !wordly(at(t, i)); }
static BOOL dash(unichar c) { return c == '-' || c == 0x2013 || c == 0x2014; }

/* Whether the lower-case word (or words: a space stands for one or more) is at i, whole. */
static NSInteger
word(const Text *t, NSInteger i, const char *w)
{
    for (; *w; w++) {
        if (*w == ' ') {
            if (low(t, i) != ' ') return 0;
            while (low(t, i) == ' ') i++;
        } else if (low(t, i++) != (unichar)(unsigned char)*w) {
            return 0;
        }
    }
    return ends(t, i) ? i : 0;
}

/* The first of a list of words at i; *which is its place. */
static NSInteger
word_of(const Text *t, NSInteger i, const char *const *list, int *which)
{
    for (int k = 0; list[k]; k++) {
        NSInteger e = word(t, i, list[k]);
        if (e) {
            if (which) *which = k;
            return e;
        }
    }
    return 0;
}

static NSInteger
number(const Text *t, NSInteger i, int most, int *value)
{
    NSInteger from = i;
    int v = 0;
    while (digit(at(t, i)) && i - from < most) v = v * 10 + (at(t, i++) - '0');
    if (i == from || digit(at(t, i))) return 0;
    *value = v;
    return i;
}

static NSInteger
spaces(const Text *t, NSInteger i)
{
    while (at(t, i) == ' ' || at(t, i) == 0xa0 || at(t, i) == '\t') i++;
    return i;
}

/* MARK: - Times */

typedef struct {
    NSInteger end;
    int h, m, s;
    int half;      /* 'a', 'p', or 0 when not said */
    BOOL exact;    /* 24-hour, or a name */
    BOOL seconds, bare, named;
    NSString *zone;
} Clock;

static NSInteger
clock_zone(const Text *t, NSInteger i, NSString **zone)
{
    static const struct { const char *name; int kind; const char *zone; } zones[] = { /* 1: only in capitals */
        { "eastern", 0, "America/New_York" }, { "est", 1, "America/New_York" }, { "edt", 1, "America/New_York" }, { "et", 1, "America/New_York" },
        { "central", 0, "America/Chicago" }, { "cst", 1, "America/Chicago" }, { "cdt", 1, "America/Chicago" }, { "ct", 1, "America/Chicago" },
        { "mountain", 0, "America/Phoenix" }, { "mst", 1, "America/Phoenix" }, { "mdt", 1, "America/Denver" }, { "mt", 1, "America/Denver" },
        { "pacific", 0, "America/Los_Angeles" }, { "pst", 0, "America/Los_Angeles" }, { "pdt", 0, "America/Los_Angeles" }, { "pt", 1, "America/Los_Angeles" },
        { "cet", 1, "Europe/Paris" }, { "cest", 1, "Europe/Paris" }, { "bst", 1, "Europe/London" }, { "wet", 1, "Europe/Lisbon" }, { "eet", 1, "Europe/Athens" },
        { "ist", 1, "Asia/Kolkata" }, { "jst", 1, "Asia/Tokyo" }, { "kst", 1, "Asia/Seoul" }, { "hkt", 1, "Asia/Hong_Kong" },
        { "akst", 1, "America/Juneau" }, { "hst", 1, "Pacific/Honolulu" }, { "nzst", 1, "Pacific/Auckland" }, { "z", 1, "GMT" },
    };
    NSInteger from = i;
    i = spaces(t, i);
    if (at(t, i) == '(') i++;
    for (size_t k = 0; k < sizeof zones / sizeof *zones; k++) {
        NSInteger e = word(t, i, zones[k].name);
        if (!e || (zones[k].kind && !upper(at(t, i)))) continue;
        NSInteger more = zones[k].kind ? 0 : word(t, e, " time");
        *zone = @(zones[k].zone);
        return more ?: e;
    }
    BOOL named = word(t, i, "gmt") || word(t, i, "utc");
    if (named) i += 3;
    /* +0200, +02:00, and after GMT +2 too */
    if (at(t, i) == '+' || (dash(at(t, i)) && (named || i > from))) {
        int h, m = 0, sign = at(t, i) == '+' ? 1 : -1;
        NSInteger e = number(t, i + 1, 4, &h);
        if (e && e - i == 5) {
            m = h % 100;
            h /= 100;
        } else if (e && e - i <= 3 && at(t, e) == ':') {
            NSInteger f = number(t, e + 1, 2, &m);
            e = f && f - e == 3 ? f : 0;
        } else if (!named) {
            e = 0;
        }
        if (e && h <= 14 && m < 60 && ends(t, e)) {
            *zone = [NSString stringWithFormat:@"GMT%c%02d%02d", sign > 0 ? '+' : '-', h, m];
            if (!h && !m) *zone = @"GMT";
            return e;
        }
    }
    if (!named) return 0;
    *zone = @"GMT";
    return i;
}

static NSInteger
half_of_day(const Text *t, NSInteger i, int *half)
{
    i = at(t, i) == ' ' ? i + 1 : i;
    unichar c = low(t, i);
    if (c != 'a' && c != 'p') return 0;
    NSInteger e = 0;
    if (low(t, i + 1) == 'm' && ends(t, i + 2)) e = i + 2;
    else if (low(t, i + 1) == '.' && low(t, i + 2) == 'm' && ends(t, i + 3)) e = i + 3 + (at(t, i + 3) == '.');
    if (e) *half = c;
    return e;
}

/* One time at i; an hour alone (5) only when bare is allowed; last when it ends a range. */
static NSInteger
time_at(const Text *t, NSInteger i, BOOL bare, BOOL last, Clock *c)
{
    memset(c, 0, sizeof *c);
    NSInteger e;
    if ((e = word(t, i, "noon")) || (e = word(t, i, "midnight"))) {
        c->h = low(t, i) == 'n' ? 12 : 24;
        c->exact = c->named = YES;
        return c->end = e;
    }
    unichar before = at(t, i - 1);
    if (i && !last && (wordly(before) || (strchr(".:/-$#+", before < 0x80 ? before : 'x') && before && digit(at(t, i - 2))) || before == '$' || before == '#')) return 0;
    if (!(e = number(t, i, 2, &c->h))) return 0;
    NSInteger f;
    if (at(t, e) == ':' && (f = number(t, e + 1, 2, &c->m)) && f - e == 3 && c->m < 60) {
        e = f;
        if (at(t, e) == ':' && (f = number(t, e + 1, 2, &c->s)) && f - e == 3 && c->s < 60) {
            e = f;
            c->seconds = YES;
            if (at(t, e) == '.' && digit(at(t, e + 1)))
                for (e++; digit(at(t, e)); e++) {}
        }
        if ((f = half_of_day(t, e, &c->half))) e = f;
    } else if (low(t, e) == 'h' && (f = number(t, e + 1, 2, &c->m)) && f - e == 3 && c->m < 60) {
        e = f;
        c->exact = YES;
    } else if (at(t, e) == '.' && (f = number(t, e + 1, 2, &c->m)) && f - e == 3 && c->m < 60 && half_of_day(t, f, &c->half)) {
        e = half_of_day(t, f, &c->half);
    } else {
        c->m = 0;
        if ((f = half_of_day(t, e, &c->half))) e = f;
        else if ((f = word(t, e, " o'clock")) || (f = word(t, e, "o'clock"))) e = f;
        else if ((f = word(t, e, " h"))) e = f;
        else if (bare && c->h) c->bare = YES;
        else return 0;
    }
    unichar next = at(t, e);
    if (wordly(next) && !(next == 'Z' && !c->bare)) return 0;
    if (((next == ':' || next == '.' || next == '/') && digit(at(t, e + 1))) || (c->bare && (next == '/' || next == '%' || next == ':'))) return 0;
    if (c->h > 23 || (c->half && (c->h > 12 || !c->h)) || (c->bare && c->h > 12)) return 0;
    if (!c->half && (c->h > 12 || !c->h || (at(t, i) == '0' && !c->bare))) c->exact = YES;
    if (c->half) {
        c->h = c->h % 12 + (c->half == 'p' ? 12 : 0);
        c->exact = YES;
    }
    if (!c->bare && (f = clock_zone(t, e, &c->zone))) e = f;
    return c->end = e;
}

/* What comes between a beginning and an end: a dash, "to", "until". */
static NSInteger
range_sign(const Text *t, NSInteger i, BOOL between)
{
    static const char *const words[] = { "to", "until", "till", "through", "thru", NULL };
    NSInteger from = i = spaces(t, i), e;
    if (dash(at(t, i))) return spaces(t, i + 1);
    if (from && at(t, from - 1) == ' ') {
        if ((e = word_of(t, i, words, NULL)) || (between && (e = word(t, i, "and"))))
            return at(t, e) == ' ' ? spaces(t, e) : 0;
    }
    return 0;
}

typedef struct {
    NSInteger end;
    Clock from, to;
    BOOL range;
} Clocks;

/* A time or a range of times. An hour alone may begin a range whose end says which half of the
   day it means ("3-5pm"), and with a day beside it (bare) a range may be two such ("Friday 10-11"). */
static NSInteger
clocks(const Text *t, NSInteger i, BOOL bare, BOOL bare_range, BOOL between, Clocks *c)
{
    memset(c, 0, sizeof *c);
    NSInteger e = time_at(t, i, YES, NO, &c->from), r;
    if (!e) return 0;
    if ((r = range_sign(t, e, between)) && (r = time_at(t, r, YES, YES, &c->to)) &&
        (!c->to.bare || !c->from.bare || bare_range) && (!c->from.bare || c->to.half || c->to.named || (c->to.bare && bare_range))) {
        c->range = YES;
        if (c->to.zone && !c->from.zone) c->from.zone = c->to.zone;
        else if (c->from.zone && !c->to.zone) c->to.zone = c->from.zone;
        if (!c->from.exact && c->to.half) { /* the end's half, or the other when that would come after it */
            int h = c->from.h % 12 + (c->to.half == 'p' ? 12 : 0);
            if (h * 60 + c->from.m >= c->to.h * 60 + c->to.m) h = (h + 12) % 24;
            c->from.h = h;
            c->from.exact = YES;
        } else if (!c->to.exact && c->from.exact && c->to.h < 13) {
            if (c->to.h * 60 + c->to.m <= c->from.h * 60 + c->from.m && c->to.h < 12) c->to.h += 12;
            c->to.exact = YES;
        }
        return c->end = r;
    }
    if (c->from.bare && !bare) return 0;
    return c->end = e;
}

/* MARK: - Days */

typedef struct {
    NSInteger end;
    enum { DAY_DATE, DAY_WEEK, DAY_AWAY } kind;
    int y, m, d;    /* DAY_DATE; y 0 when not written */
    int weekday;    /* DAY_WEEK: 0 Sunday */
    int which;      /* 0, 'n'ext, 'l'ast, 'w' of next week */
    int away;       /* DAY_AWAY: days from today */
    int hour;       /* a part of the day's ("morning"), or -1 */
    BOOL late;      /* hours beside it are in the afternoon */
    BOOL early;
    BOOL alone;     /* one word, nothing else */
    BOOL weak;      /* needs a time beside it: "3/5", "Sat" */
    BOOL no_time;   /* ("Sun 5pm" is just the time) */
    BOOL figures;   /* a day of the month that a range may go on from: "March 5" */
} Day;

static const char *const weekdays[] = { "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", NULL };
static const char *const short_weekdays[] = { "sun", "mon", "tue", "wed", "thu", "fri", "sat", "tues", "thurs", "thur", "weds", NULL };
static const int short_weekday[] = { 0, 1, 2, 3, 4, 5, 6, 2, 4, 4, 3 };
static const char *const months[] = { "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november",
    "december", "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec", "sept", NULL };

static NSInteger
month_name(const Text *t, NSInteger i, int *m)
{
    int k;
    NSInteger e = word_of(t, i, months, &k);
    if (!e) return 0;
    *m = k == 24 ? 9 : k % 12 + 1;
    return k > 11 && at(t, e) == '.' ? e + 1 : e;
}

/* 5, 5th */
static NSInteger
month_day(const Text *t, NSInteger i, int *d, BOOL *ordinal)
{
    NSInteger e = number(t, i, 2, d);
    if (!e || *d < 1 || *d > 31) return 0;
    unichar a = low(t, e), b = low(t, e + 1);
    BOOL th = ((a == 't' && b == 'h') || (a == 's' && b == 't') || (a == 'n' && b == 'd') || (a == 'r' && b == 'd')) && ends(t, e + 2);
    if (ordinal) *ordinal = th;
    if (th) return e + 2;
    return ends(t, e) ? e : 0;
}

/* ", 2027", " 2027", "-2027" */
static NSInteger
year_after(const Text *t, NSInteger i, int *y)
{
    NSInteger e = i;
    if (at(t, e) == ',') e++;
    if (dash(at(t, e)) && e == i) e++;
    else e = spaces(t, e);
    if (e == i) return 0;
    int v;
    NSInteger f = number(t, e, 4, &v);
    if (!f || f - e != 4 || v < 1000 || v > 2999 || !ends(t, f) || (at(t, f) == ':' && digit(at(t, f + 1)))) return 0;
    *y = v;
    return f;
}

/* The order the user's locale writes a date's figures in: "ymd", "mdy" or "dmy". */
static NSString *
figure_order(void)
{
    static NSString *last, *order;
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    NSString *name = [[NSLocale currentLocale] localeIdentifier];
    [lock lock];
    if (!order || ![last isEqualToString:name]) {
        NSString *format = [NSDateFormatter dateFormatFromTemplate:@"yMd" options:0 locale:[NSLocale currentLocale]] ?: @"M/d/y";
        NSMutableString *o = [NSMutableString string];
        for (NSUInteger k = 0; k < [format length]; k++) {
            unichar c = [format characterAtIndex:k] | 0x20;
            if ((c == 'y' || c == 'm' || c == 'd') && [o rangeOfString:[NSString stringWithCharacters:&c length:1]].location == NSNotFound)
                [o appendFormat:@"%C", c];
        }
        [order release];
        [last release];
        order = [([o length] == 3 ? o : @"mdy") copy];
        last = [name copy];
    }
    NSString *result = [[order retain] autorelease];
    [lock unlock];
    return result;
}

static BOOL good_day(int m, int d) { return m >= 1 && m <= 12 && d >= 1 && d <= 31; }
static int full_year(int y) { return y >= 100 ? y : y < 70 ? 2000 + y : 1900 + y; }

/* 2027-03-05, 20270305, 3/5/2027, 3.5.2027, 3/5/27, 3/5 */
static NSInteger
figures(const Text *t, NSInteger i, Day *d)
{
    unichar before = at(t, i - 1);
    if (i && (wordly(before) || ((before == '.' || before == '/' || dash(before)) && i > 1 && wordly(at(t, i - 2))) || before == '$' || before == '#')) return 0;
    int v[3];
    NSInteger e[3], n[3], p = i;
    BOOL day_first = [figure_order() rangeOfString:@"d"].location < [figure_order() rangeOfString:@"m"].location;
    d->kind = DAY_DATE;
    if (number(t, i, 8, &v[0]) == i + 8 && ends(t, i + 8) && v[0] / 10000 >= 1900 && v[0] / 10000 < 2100 && good_day(v[0] / 100 % 100, v[0] % 100)) {
        d->y = v[0] / 10000;
        d->m = v[0] / 100 % 100;
        d->d = v[0] % 100;
        return d->end = i + 8;
    }
    if (number(t, i, 8, &v[0]) == i + 8 && at(t, i + 8) == 'T' && digit(at(t, i + 9)) && good_day(v[0] / 100 % 100, v[0] % 100)) {
        d->y = v[0] / 10000;
        d->m = v[0] / 100 % 100;
        d->d = v[0] % 100;
        return d->end = i + 8;
    }
    unichar sep = 0;
    int k = 0;
    for (; k < 3; k++) {
        if (k) {
            unichar c = at(t, p);
            if ((k == 1 ? !(c == '/' || c == '-' || c == '.') : c != sep) || !digit(at(t, p + 1))) break;
            sep = c;
            p++;
        }
        if (!(e[k] = number(t, p, 4, &v[k]))) return 0;
        n[k] = e[k] - p;
        p = e[k];
    }
    if (k < 2 || (wordly(at(t, p)) && !(low(t, p) == 't' && k == 3 && n[0] == 4)) ||
        ((at(t, p) == '.' || at(t, p) == '/' || at(t, p) == '-') && digit(at(t, p + 1)))) return 0;
    if (k == 2) {
        if (sep != '/' || n[0] > 2 || n[1] > 2) return 0;
        BOOL turn = day_first ? good_day(v[1], v[0]) : !good_day(v[0], v[1]);
        d->m = v[turn];
        d->d = v[!turn];
        d->weak = n[0] + n[1] < 3;
        return good_day(d->m, d->d) ? d->end = p : 0;
    }
    if (n[0] == 4) {
        d->y = v[0];
        d->m = v[1];
        d->d = v[2];
        return n[1] < 3 && n[2] < 3 && good_day(d->m, d->d) ? d->end = p : 0;
    }
    if (n[0] > 2 || n[1] > 2 || n[2] == 3 || n[2] == 1 || (n[2] == 2 && sep == '.')) return 0;
    static const char *const orders[] = { "ymd", "mdy", "dmy" };
    NSString *own = figure_order();
    for (int o = -1; o < 3; o++) {
        const char *order = o < 0 ? [own UTF8String] : orders[o];
        if (n[2] == 4 && order[2] != 'y') {
            if (o >= 0) continue;
            order = "mdy";
        }
        for (int j = 0; j < 3; j++) *(order[j] == 'y' ? &d->y : order[j] == 'm' ? &d->m : &d->d) = v[j];
        if (good_day(d->m, d->d)) {
            d->y = full_year(d->y);
            return d->end = p;
        }
    }
    return 0;
}

/* March 5, March 5th, 2027, 5 March 2027, 13th of March, 5-Mar-2027, 05 Mar 27 */
static NSInteger
written(const Text *t, NSInteger i, Day *d)
{
    NSInteger e, f;
    d->kind = DAY_DATE;
    if ((e = month_name(t, i, &d->m))) {
        f = at(t, e) == '-' ? e + 1 : spaces(t, e);
        if (f == e || !(e = month_day(t, f, &d->d, NULL)) || (at(t, e) == ':' && digit(at(t, e + 1)))) return 0;
        int half;
        if (half_of_day(t, e, &half)) return 0;
        d->figures = YES;
        if ((f = year_after(t, e, &d->y))) e = f;
        return d->end = e;
    }
    if (i && (wordly(at(t, i - 1)) || at(t, i - 1) == '$' || (strchr("./-:", at(t, i - 1) < 0x80 ? at(t, i - 1) : 'x') && i > 1 && digit(at(t, i - 2))))) return 0;
    if (!(e = month_day(t, i, &d->d, NULL))) return 0;
    if ((f = word(t, e, " of"))) e = f;
    f = at(t, e) == '-' ? e + 1 : spaces(t, e);
    if (f == e || !(e = month_name(t, f, &d->m))) return 0;
    if ((f = year_after(t, e, &d->y))) return d->end = f;
    int y;
    f = at(t, e) == '-' ? e + 1 : spaces(t, e);
    if (f > e && (f = number(t, f, 2, &y)) && digit(at(t, f - 2)) && ends(t, f) && at(t, f) != ':' && !half_of_day(t, f, &(int){ 0 })) {
        d->y = full_year(y);
        e = f;
    }
    return d->end = e;
}

static NSInteger
part_of_day(const Text *t, NSInteger i, Day *d)
{
    static const char *const parts[] = { "morning", "afternoon", "evening", "night", NULL };
    static const int hours[] = { 9, 15, 17, 18 };
    int k;
    NSInteger e = word_of(t, i, parts, &k);
    if (!e) return 0;
    d->hour = hours[k];
    d->late = k > 0;
    d->early = !k;
    return e;
}

static NSInteger
day(const Text *t, NSInteger i, Day *d)
{
    memset(d, 0, sizeof *d);
    d->hour = -1;
    NSInteger e, f;
    int k;

    /* days counted from today */
    static const char *const names[] = { "today", "tomorrow", "tmrw", "yesterday", "tonight", "the day after tomorrow", "day after tomorrow", NULL };
    static const int away[] = { 0, 1, 1, -1, 0, 2, 2 };
    if ((e = word_of(t, i, names, &k))) {
        d->kind = DAY_AWAY;
        d->away = away[k];
        d->alone = k < 5;
        if (k == 4) {
            d->hour = 18;
            d->late = YES;
        } else if (at(t, e) == ' ' && (f = part_of_day(t, spaces(t, e), d))) {
            d->alone = NO;
            e = f;
        }
        return d->end = e;
    }
    if ((e = word(t, i, "this")) && (f = part_of_day(t, spaces(t, e), d))) {
        if (d->hour == 17) d->hour = 18;
        d->kind = DAY_AWAY;
        return d->end = f;
    }
    if ((e = word(t, i, "in")) && at(t, e) == ' ') {
        static const char *const counts[] = { "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", NULL };
        BOOL spelled = NO;
        e = spaces(t, e);
        if ((f = word_of(t, e, counts, &k))) {
            k++;
            spelled = YES;
        } else {
            f = number(t, e, 3, &k);
        }
        d->kind = DAY_AWAY;
        if (f && k && ((e = word(t, f, " day")) || (!spelled && (e = word(t, f, " days"))))) d->away = k;
        else if (f && k && ((e = word(t, f, " week")) || (e = word(t, f, " weeks")))) d->away = 7 * k;
        else return 0;
        return d->end = e;
    }

    /* days of the week */
    NSInteger from = i;
    int which = 0;
    if ((e = word(t, i, "next")) || (e = word(t, i, "last"))) which = low(t, i);
    else if ((e = word(t, i, "this")) || (e = word(t, i, "coming"))) which = 't';
    if (e && at(t, e) == ' ') {
        from = spaces(t, e);
        if (which == 'n' && (e = word(t, from, "week")) && at(t, e) == ' ') {
            from = spaces(t, e);
            which = 'w';
        }
    } else {
        which = 0;
    }
    BOOL brief = NO;
    if (!(e = word_of(t, from, weekdays, &k)) && (e = word_of(t, from, short_weekdays, &k))) {
        brief = YES;
        if (which && low(t, from) == 's') return 0;
        d->weak = !which && k != 5 && k != 8;
        d->no_time = k == 0;
        k = short_weekday[k];
    }
    if (e) {
        d->kind = DAY_WEEK;
        d->weekday = k;
        d->which = which == 't' ? 0 : which;
        if (which) return d->end = (f = at(t, e) == ' ' ? part_of_day(t, spaces(t, e), d) : 0) ?: e;
        if (at(t, e) == ' ' && ((f = word(t, e, " next week")) || (f = word(t, e, " of next week")))) {
            d->which = 'w';
            d->weak = NO;
            return d->end = f;
        }
        if (at(t, e) == ' ' && (f = part_of_day(t, spaces(t, e), d))) {
            d->weak = NO;
            return d->end = f;
        }
        /* the date of it: Friday, March 5; Sat 3/7; Friday the 13th; Friday 7 */
        f = e;
        if (brief && at(t, f) == '.') f++;
        if (at(t, f) == ',') f++;
        NSInteger g = spaces(t, f);
        if (g > f) {
            Day date;
            memset(&date, 0, sizeof date);
            date.hour = -1;
            if (written(t, g, &date) || (memset(&date, 0, sizeof date), date.hour = -1, figures(t, g, &date))) {
                date.weak = NO;
                *d = date;
                return d->end;
            }
            NSInteger the = word(t, g, "the");
            int n;
            BOOL th;
            if (the) g = spaces(t, the);
            int half;
            if (at(t, f - 1) != ',' && (f = month_day(t, g, &n, &th)) && (th || !the) && !range_sign(t, f, NO) && !half_of_day(t, f, &half) &&
                at(t, f) != ':' && at(t, f) != '/' && at(t, f) != '.' && !word(t, f, " o'clock")) {
                memset(d, 0, sizeof *d);
                d->hour = -1;
                d->kind = DAY_DATE;
                d->d = n;
                return d->end = f;
            }
        }
        d->alone = YES;
        return d->end = e;
    }
    if (which) return 0;

    if (!written(t, i, d)) {
        memset(d, 0, sizeof *d);
        d->hour = -1;
        if (!figures(t, i, d)) return 0;
    }
    e = d->end;
    /* March 5, 2027 (Friday) */
    if (at(t, e) == ' ' && at(t, e + 1) == '(' && ((f = word_of(t, e + 2, weekdays, NULL)) || (f = word_of(t, e + 2, short_weekdays, NULL))) && at(t, f) == ')')
        e = f + 1;
    else if (at(t, e) == ' ' && (f = part_of_day(t, spaces(t, e), d)))
        e = f;
    return d->end = e;
}

/* MARK: - A moment: a day, a time, or both */

typedef struct {
    NSInteger end;
    BOOL has_day, has_days, has_clock;
    Day day, last; /* last: the end of a range of days */
    Clocks clock;
} Moment;

static NSInteger
days(const Text *t, NSInteger i, Moment *m)
{
    NSInteger e = 0, r, f;
    int d1, d2;
    memset(m, 0, sizeof *m);
    /* 5-7 March */
    if ((e = month_day(t, i, &d1, NULL)) && (r = range_sign(t, e, NO)) && (f = month_day(t, r, &d2, NULL)) && d2 > d1) {
        int month;
        NSInteger g = at(t, f) == ' ' ? month_name(t, spaces(t, f), &month) : 0;
        if (g && (!i || !wordly(at(t, i - 1)))) {
            Day last;
            memset(&last, 0, sizeof last);
            last.hour = -1;
            last.kind = DAY_DATE;
            last.m = month;
            last.d = d2;
            last.end = year_after(t, g, &last.y) ?: g;
            m->day = m->last = last;
            m->day.d = d1;
            m->has_day = m->has_days = YES;
            return m->end = last.end;
        }
    }
    if (!(e = day(t, i, &m->day))) return 0;
    m->has_day = YES;
    if (m->day.kind != DAY_AWAY && m->day.hour < 0 && (r = range_sign(t, e, NO))) {
        /* March 5-7, 2027 */
        if (m->day.figures && (f = month_day(t, r, &d2, NULL)) && d2 > m->day.d && at(t, f) != ':' && at(t, f) != '/' &&
            !half_of_day(t, f, &(int){ 0 }) && !month_name(t, spaces(t, f), &(int){ 0 })) {
            m->last = m->day;
            m->last.d = d2;
            if ((e = year_after(t, f, &m->last.y)) && !m->day.y) m->day.y = m->last.y;
            m->has_days = YES;
            return m->end = m->last.end = e ?: f;
        }
        Day last;
        if (day(t, r, &last) && last.kind == m->day.kind && last.hour < 0) {
            /* ("Mon-Fri", and "Friday 5pm - Saturday 6pm" is seen to by the caller) */
            if (last.y && !m->day.y) m->day.y = last.y;
            m->last = last;
            m->has_days = YES;
            m->day.weak = NO;
            return m->end = last.end;
        }
    }
    return m->end = e;
}

static NSInteger
between_day_and_time(const Text *t, NSInteger i, BOOL *at_word)
{
    static const char *const words[] = { "at", "from", "between", "@", NULL };
    NSInteger f = i;
    if (at_word) *at_word = NO;
    if (at(t, f) == ',') f++;
    if (at(t, f) != ' ' && at(t, f) != '\t') return 0;
    f = spaces(t, f);
    int k;
    NSInteger e = word_of(t, f, words, &k);
    if (at(t, f) == '@' && at(t, f + 1) == ' ') e = f + 1, k = 0;
    if (e) {
        if (at_word) *at_word = k != 1 && k != 2;
        return spaces(t, e);
    }
    return f;
}

static NSInteger
moment(const Text *t, NSInteger i, BOOL alone, Moment *m)
{
    NSInteger e = days(t, i, m), f, g;
    BOOL at_word;
    if (e) {
        Clocks c;
        if (low(t, e) == 't' && m->day.kind == DAY_DATE && !m->has_days) { /* 2027-03-05T14:30:00Z */
            Text rest = *t;
            unichar *copy = NULL;
            Clock one;
            if (digit(at(t, e + 1)) && digit(at(t, e + 2)) && at(t, e + 3) == ':') {
                /* (the letter before it isn't part of a word) */
                copy = malloc((size_t)t->n * sizeof(unichar));
                memcpy(copy, t->s, (size_t)t->n * sizeof(unichar));
                copy[e] = ' ';
                rest.s = copy;
                if (time_at(&rest, e + 1, NO, NO, &one)) {
                    m->clock.from = one;
                    m->clock.from.exact = YES;
                    m->has_clock = YES;
                    m->end = one.end;
                }
                free(copy);
            }
            return m->end;
        }
        if ((f = between_day_and_time(t, e, &at_word)) && (g = clocks(t, f, at_word, m->day.kind == DAY_WEEK || !at_word, NO, &c)) && !m->day.no_time) {
            m->clock = c;
            m->has_clock = YES;
            return m->end = g;
        }
        return (m->day.weak || (m->day.no_time && m->day.alone)) && alone ? 0 : e;
    }
    /* a time, and the day it's on */
    Clocks c;
    BOOL just_at = i >= 3 && low(t, i - 1) == ' ' && low(t, i - 2) == 't' && low(t, i - 3) == 'a';
    if (!(e = clocks(t, i, YES, NO, YES, &c))) return 0;
    f = at(t, e) == ',' ? e + 1 : e;
    if (at(t, f) == ' ') {
        f = spaces(t, f);
        if ((g = word(t, f, "on"))) f = spaces(t, g);
        Moment on;
        if ((g = days(t, f, &on)) && (!c.from.bare || just_at || low(t, i - 1) == ' ') && !(c.from.bare && !just_at)) {
            Clocks another;
            NSInteger h = between_day_and_time(t, g, NULL);
            /* (5pm, March 6 3pm: that's the next one's day) */
            if (!(h && at(t, e) == ',' && clocks(t, h, NO, NO, NO, &another))) {
                *m = on;
                m->clock = c;
                m->has_clock = YES;
                return m->end = g;
            }
        }
    }
    if (c.from.bare && !c.range) return 0;
    if (c.from.named && !c.range && alone && !just_at) return 0;
    memset(m, 0, sizeof *m);
    m->clock = c;
    m->has_clock = YES;
    return m->end = e;
}

/* MARK: - When that is */

typedef struct {
    NSCalendar *calendar;
    NSDate *now;
    NSDateComponents *today;
} Now;

static NSDate *
noon(const Now *now, int y, int m, int d, int h, int minute, int s, NSCalendar *calendar)
{
    NSDateComponents *c = [[[NSDateComponents alloc] init] autorelease];
    c.year = y;
    c.month = m;
    c.day = d + h / 24;
    c.hour = h % 24;
    c.minute = minute;
    c.second = s;
    return [calendar ?: now->calendar dateFromComponents:c];
}

static void
place(const Now *now, const Day *d, int *y, int *m, int *day)
{
    int ty = (int)now->today.year, tm = (int)now->today.month, td = (int)now->today.day;
    if (d->kind == DAY_DATE) {
        *m = d->m ?: tm;
        *day = d->d;
        *y = d->y;
        if (!*y) { /* the one nearest, looking back two months */
            *y = ty;
            if (d->m && tm - d->m >= 3) (*y)++;
            else if (d->m && d->m - tm >= 11) (*y)--;
        }
        return;
    }
    int offset = d->away;
    if (d->kind == DAY_WEEK) {
        int wd = (int)now->today.weekday - 1, ahead = (d->weekday - wd + 6) % 7 + 1; /* 1...7 */
        if (d->which == 'l') offset = d->weekday - wd - 7; /* in the week before this one */
        else if (d->which == 'w') offset = 7 - wd + d->weekday;
        else offset = d->which == 'n' && ahead <= 3 ? ahead + 7 : ahead;
    }
    *y = ty;
    *m = tm;
    *day = td + offset;
}

/* The hour of a time that doesn't say which half of the day it's in. */
static int
hour_of(const Now *now, const Clock *c, const Day *d, BOOL range, BOOL late)
{
    if (c->exact) return c->h;
    if (d && (d->late || late) && !(d->hour == 15 && c->h == 12)) return c->h == 12 ? (d->hour == 18 ? 24 : 12) : c->h + 12;
    if (d && d->early) return c->h;
    int h = c->h < 8 ? c->h + 12 : c->h;
    if (!d && !range && h != 12 && !c->seconds) {
        int then = h * 60 + c->m, current = (int)(now->today.hour * 60 + now->today.minute);
        if (then < current) h = (h + 12) % 24;
    }
    return h;
}

static NSCalendar *
calendar_in(const Now *now, NSString *zone)
{
    NSCalendar *c = [[now->calendar copy] autorelease];
    c.timeZone = [NSTimeZone timeZoneWithName:zone] ?: [NSTimeZone timeZoneWithAbbreviation:zone] ?: now->calendar.timeZone;
    return c;
}

static NSInteger
find_date(const Text *t, NSInteger i, const Now *now, NSMutableDictionary *found)
{
    static const char *const openings[] = { "from", "between", "until", "through", "before", "after", "starting", NULL };
    static const char *const meals[] = { "breakfast", "brunch", "lunch", "dinner", NULL };
    static const int meal_hours[] = { 9, 11, 12, 18 };
    int opening = -1, meal = -1;
    NSInteger from = i, e, f;
    if ((e = word_of(t, i, openings, &opening))) {
        if (at(t, e) != ' ') return 0;
        i = spaces(t, e);
    } else if ((e = word_of(t, i, meals, &meal))) {
        if (at(t, e) != ' ') return 0;
        i = spaces(t, e);
        if ((f = word(t, i, "on")) || (f = word(t, i, "at"))) i = spaces(t, f);
    }
    Moment a, b;
    if (!(e = moment(t, i, opening < 0 && meal < 0, &a))) return 0;
    if ((meal >= 0 && !a.has_day) || (opening >= 0 && a.has_day && a.day.weak && !a.has_clock)) return 0;
    BOOL two = NO;
    NSInteger r;
    if (a.has_day && a.has_clock && !a.has_days && !a.clock.range && (r = range_sign(t, e, NO)) && (f = moment(t, r, NO, &b)) && b.has_day && b.has_clock &&
        !b.clock.range && !b.has_days) {
        two = YES;
        e = f;
    }
    BOOL range = two || a.has_days || a.clock.range;
    BOOL open = NO, until = NO;
    if (!range) {
        if (opening == 1) return 0;
        if (opening == 0) open = YES;
        else if (opening == 2) until = YES;
        else if (opening >= 3) {
            if (!a.has_day) return 0;
            if (opening < 5) until = YES;
            else open = YES;
        }
    } else if (opening > 1) {
        return 0;
    }

    int y, m, d;
    NSDate *start, *end = nil;
    const Day *day = a.has_day ? &a.day : NULL;
    BOOL all = !a.has_clock && a.day.hour < 0 && meal < 0;
    NSString *zone = a.has_clock ? a.clock.from.zone : nil, *last_zone = nil;
    if (day) {
        place(now, day, &y, &m, &d);
    } else {
        y = (int)now->today.year;
        m = (int)now->today.month;
        d = (int)now->today.day;
    }
    int h = 12;
    if (a.has_clock) h = hour_of(now, &a.clock.from, day, a.clock.range, meal == 3);
    else if (a.day.hour >= 0) h = a.day.hour;
    else if (meal >= 0) h = meal_hours[meal];
    start = noon(now, y, m, d, h, a.has_clock ? a.clock.from.m : 0, a.has_clock ? a.clock.from.s : 0, zone ? calendar_in(now, zone) : nil);
    if (two) {
        int y2, m2, d2;
        place(now, &b.day, &y2, &m2, &d2);
        last_zone = b.clock.from.zone ?: zone;
        end = noon(now, y2, m2, d2, hour_of(now, &b.clock.from, &b.day, NO, NO), b.clock.from.m, b.clock.from.s, last_zone ? calendar_in(now, last_zone) : nil);
    } else if (a.has_days) {
        int y2, m2, d2;
        place(now, &a.last, &y2, &m2, &d2);
        end = noon(now, y2, m2, d2, 12, 0, 0, nil);
        while ([end compare:start] == NSOrderedAscending && a.last.kind == DAY_WEEK) end = noon(now, y2, m2, d2 += 7, 12, 0, 0, nil);
        if ([end compare:start] == NSOrderedAscending && !a.last.y) end = noon(now, ++y2, m2, d2, 12, 0, 0, nil);
    } else if (a.clock.range) {
        last_zone = a.clock.to.zone;
        int h2 = hour_of(now, &a.clock.to, day, YES, meal == 3);
        if (!a.clock.to.exact && !a.clock.from.exact && h2 <= h && h2 < 12) h2 += 12;
        end = noon(now, y, m, d, h2, a.clock.to.m, a.clock.to.s, last_zone ? calendar_in(now, last_zone) : nil);
        if ([end compare:start] != NSOrderedDescending) end = [end dateByAddingTimeInterval:86400];
    }
    if (!start || (range && !end)) return 0;
    if (open) {
        end = [start dateByAddingTimeInterval:3600];
        last_zone = zone;
    } else if (until) {
        end = start;
        last_zone = zone;
        if (!a.has_day) {
            start = [end dateByAddingTimeInterval:-3600];
        } else {
            start = noon(now, (int)now->today.year, (int)now->today.month, (int)now->today.day, 12, 0, 0, nil);
            if ([start compare:end] != NSOrderedAscending) start = nil;
        }
    }
    if (start) found[@"start"] = start;
    if (end) found[@"end"] = end;
    if (zone) found[@"startZone"] = calendar_in(now, zone).timeZone;
    if (end && last_zone) found[@"endZone"] = calendar_in(now, last_zone).timeZone;
    found[@"allDay"] = @(all);
    found[@"seconds"] = @(a.has_clock && a.clock.from.s != 0);
    found[@"single"] = @(a.has_day && a.day.alone && !a.has_clock && !range && opening < 0 && meal < 0);
    found[@"day"] = @(a.has_day);
    found[@"from"] = @((opening == 0 || opening == 1) && !range && !open ? i : from);
    return e;
}

/* MARK: - Flights */

static NSInteger
flight_digits(const Text *t, NSInteger i, int least, NSRange *digits)
{
    NSInteger e = i;
    while (digit(at(t, e))) e++;
    if (e - i < least || e - i > 4 || wordly(at(t, e)) || at(t, e) == ')' || ((at(t, e) == ':' || at(t, e) == '-' || at(t, e) == '.' || at(t, e) == '/') && digit(at(t, e + 1))))
        return 0;
    *digits = NSMakeRange((NSUInteger)i, (NSUInteger)(e - i));
    return e;
}

/* "flight", "flight number", "flight no." and a number sign, and the space after them */
static NSInteger
flight_word(const Text *t, NSInteger i, BOOL *said)
{
    NSInteger e = word(t, i, "flight"), f;
    *said = e != 0;
    if (e) {
        i = e;
        if ((f = word(t, i, " number"))) i = f;
        else if ((f = word(t, i, " no"))) i = f + (at(t, f) == '.');
        i = spaces(t, i);
    }
    return at(t, i) == '#' ? i + 1 : i;
}

static NSInteger
find_flight(const Text *t, NSInteger i, NSMutableDictionary *found)
{
    /* the names that a number alone may follow, and those that need "flight" (1) */
    static const struct { const char *name; const char *code; int flight; } airlines[] = {
        { "aer lingus", "EI", 0 }, { "aeroflot", "SU", 0 }, { "aeromexico", "AM", 0 }, { "air berlin", "AB", 0 }, { "air canada", "AC", 0 }, { "air china", "CA", 0 },
        { "air france", "AF", 0 }, { "air india", "AI", 0 }, { "air new zealand", "NZ", 0 }, { "air transat", "TS", 0 }, { "alaska airlines", "AS", 0 },
        { "alaska", "AS", 1 }, { "alitalia", "AZ", 0 }, { "all nippon airways", "NH", 0 }, { "ana", "NH", 1 }, { "allegiant air", "G4", 0 }, { "allegiant", "G4", 1 },
        { "american airlines", "AA", 0 }, { "asiana airlines", "OZ", 0 }, { "austrian airlines", "OS", 0 }, { "avianca", "AV", 0 }, { "british airways", "BA", 0 },
        { "cathay pacific", "CX", 0 }, { "china airlines", "CI", 0 }, { "china eastern", "MU", 0 }, { "china southern", "CZ", 0 }, { "copa airlines", "CM", 0 },
        { "delta air lines", "DL", 0 }, { "delta airlines", "DL", 0 }, { "delta", "DL", 1 }, { "easyjet", "U2", 0 }, { "emirates", "EK", 1 },
        { "etihad airways", "EY", 0 }, { "etihad", "EY", 0 }, { "eva air", "BR", 0 }, { "finnair", "AY", 0 }, { "frontier airlines", "F9", 0 }, { "frontier", "F9", 1 },
        { "hainan airlines", "HU", 0 }, { "hawaiian airlines", "HA", 0 }, { "iberia", "IB", 0 }, { "icelandair", "FI", 0 }, { "indigo", "6E", 0 },
        { "japan airlines", "JL", 0 }, { "jal", "JL", 0 }, { "jetblue airways", "B6", 0 }, { "jetblue", "B6", 0 }, { "jetstar", "JQ", 0 }, { "klm", "KL", 0 },
        { "korean air", "KE", 0 }, { "lufthansa", "LH", 0 }, { "malaysia airlines", "MH", 0 }, { "norwegian", "DY", 1 }, { "philippine airlines", "PR", 0 },
        { "qantas", "QF", 0 }, { "qatar airways", "QR", 0 }, { "ryanair", "FR", 0 }, { "sas", "SK", 1 }, { "scandinavian airlines", "SK", 0 }, { "saudia", "SV", 1 },
        { "singapore airlines", "SQ", 0 }, { "skywest", "OO", 0 }, { "southwest airlines", "WN", 0 }, { "southwest", "WN", 1 }, { "spirit airlines", "NK", 0 },
        { "sun country", "SY", 0 }, { "tap portugal", "TP", 0 }, { "tap", "TP", 1 }, { "thai airways", "TG", 0 }, { "turkish airlines", "TK", 0 },
        { "united airlines", "UA", 0 }, { "united", "UA", 1 }, { "us airways", "US", 0 }, { "vietnam airlines", "VN", 0 }, { "virgin america", "VX", 0 },
        { "virgin atlantic", "VS", 0 }, { "virgin australia", "VA", 0 }, { "vueling", "VY", 0 }, { "westjet", "WS", 0 }, { "wizz air", "W6", 1 },
    };
    /* the codes that need no "flight" before them */
    static const char codes[] = "AA AC AF AK AM AS BA BR CA CM CZ DJ DL DY EI EK EV EY FI FL HA HU IB JJ JL JQ KE KL LH LX MF MH MQ MU NH NK NZ QF QJ QK QR SK SQ "
                                "SV SW SY TG TK UA VX VY WN WS XK ZH ";
    NSRange digits;
    NSInteger e;
    BOOL said;
    if (at(t, i - 1) == '(') return 0;
    if (at(t, i - 1) != '.' && at(t, i - 1) != '-')
        for (size_t k = 0; k < sizeof airlines / sizeof *airlines; k++) {
            if (!(e = word(t, i, airlines[k].name)) || at(t, e) != ' ') continue;
            NSInteger spoken = spaces(t, e), p = flight_word(t, spoken, &said);
            if (airlines[k].flight && !said) continue;
            if (!(e = flight_digits(t, p, said && !airlines[k].flight ? 1 : 2, &digits))) continue;
            found[@"airline"] = @(airlines[k].code);
            found[@"flight"] = [NSValue valueWithRange:digits];
            found[@"from"] = @(digits.length == 1 ? spoken : i);
            return e;
        }
    /* a code: two letters, or a letter and a figure */
    unichar a = low(t, i), b = low(t, i + 1);
    if (!(letter(a) || digit(a)) || !(letter(b) || digit(b)) || a >= 0x80 || b >= 0x80 || (digit(a) && digit(b))) return 0;
    char code[4] = { (char)toupper(a), (char)toupper(b), ' ', 0 };
    NSInteger p = i + 2;
    BOOL apart = NO;
    if (at(t, p) == ' ' || at(t, p) == '-') p++, apart = YES;
    if (at(t, p) == '#' && apart) p++;
    if (!(e = flight_digits(t, p, 1, &digits))) return 0;
    /* "flight" right before it */
    NSInteger q = i;
    BOOL after = NO;
    if (at(t, q - 1) == ' ') {
        while (at(t, q - 1) == ' ') q--;
        if (at(t, q - 1) == ':' || at(t, q - 1) == '.') q--;
        for (int k = 0; k < 2 && !after; k++) {
            NSInteger w = q;
            while (w > 0 && letter(at(t, w - 1))) w--;
            if (word(t, w, "flight")) after = YES;
            else if (word(t, w, "number") || word(t, w, "no")) for (q = w; at(t, q - 1) == ' '; q--) {}
            else break;
        }
    }
    static const char with_figures[] = "A3 B6 D7 D8 F9 G3 G4 H2 S7 U2 U6 W6 X3 0B 3U 5J 6B 6E 9C 9W ";
    static const char no_airline[] = "DH KR LL LS ";
    if (strstr(no_airline, code)) return 0;
    if (after && (digit(a) || digit(b)) && !strstr(with_figures, code)) return 0;
    if (!after && ((!upper(at(t, i)) && !strstr("UA DL AA ", code)) || !strstr(codes, code) || digits.length < 2)) return 0;
    if (digits.length < 2 && !apart) return 0;
    code[2] = 0;
    if (!strcmp(code, "SW")) strcpy(code, "WN"); /* Southwest, as people write it */
    found[@"airline"] = @(code);
    found[@"flight"] = [NSValue valueWithRange:digits];
    return e;
}

/* MARK: - Postal addresses */

static const char *const strong_streets[] = { "street", "st", "road", "rd", "avenue", "ave", "dr", "lane", "ln", "boulevard", "blvd", "pl", "crescent", "parkway",
    "pkwy", "highway", "hwy", "route", "alley", "freeway", "expressway", NULL };
static const char *const weak_streets[] = { "drive", "court", "ct", "place", "plaza", "terrace", "way", "circle", "cir", "loop", "row", "gardens", "grove",
    "center", "run", "cove", NULL };
static const char *const other_streets[] = { "square", "sq", "trail", "walk", "path", "close", "hill", "mews", "park", "point", "ridge", "view", "bend", "crossing",
    "turnpike", "pike", NULL };
static const char *const directions[] = { "north", "south", "east", "west", "ne", "nw", "se", "sw", "n", "s", "e", "w", NULL };

/* A word of a name: letters, figures, and the marks that hold them together. */
static NSInteger
name_word(const Text *t, NSInteger i)
{
    NSInteger e = i;
    while (wordly(at(t, e)) || ((at(t, e) == '\'' || at(t, e) == 0x2019 || at(t, e) == '-') && wordly(at(t, e + 1)))) e++;
    if (e > i && e - i <= 3 && at(t, e) == '.' && at(t, e + 1) == ' ') e++;
    return e;
}

static BOOL
capital(const Text *t, NSInteger i)
{
    return upper(at(t, i));
}

/* Apt 4, Suite 100, #5, 3rd Floor, PO Box 5 */
static NSInteger
unit(const Text *t, NSInteger i)
{
    static const char *const units[] = { "suite", "ste", "apt", "apartment", "unit", "flat", "floor", "fl", "room", "rm", "bldg", "building", "po box", "p.o. box", NULL };
    NSInteger e, f;
    if (at(t, i) == '#') {
        for (e = i + 1; wordly(at(t, e)); e++) {}
        return e > i + 1 ? e : 0;
    }
    if ((e = word_of(t, i, units, NULL))) {
        if (at(t, e) == '.') e++;
        if (at(t, e) != ' ') return 0;
        e = spaces(t, e);
        if (at(t, e) == '#') e++;
        for (f = e; wordly(at(t, f)) || (at(t, f) == '-' && wordly(at(t, f + 1))); f++) {}
        return f > e && (digit(at(t, e)) || f - e == 1) ? f : 0;
    }
    int n;
    if ((e = month_day(t, i, &n, NULL)) && letter(at(t, e - 1)) && (f = word(t, e, " floor"))) return f;
    return 0;
}

/* The street at i. *weak when only what comes after can say that it is one: 1 a city will do, 2 it takes a postal code, 3 a state. */
static NSInteger
street(const Text *t, NSInteger i, int *weak)
{
    static const char *const before_number[] = { "via", "viale", "piazza", "corso", "calle", "avenida", "plaza", "paseo", "c", "rua", "am", NULL };
    static const char *const french[] = { "rue", "avenue", "boulevard", "place", "quai", "chemin", "impasse", "bis rue", "bis avenue", "bis boulevard", NULL };
    static const char *const numbers[] = { "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", NULL };
    NSInteger e, f, g;
    *weak = 0;

    /* PO Box 123 */
    if ((e = word(t, i, "po box")) || (e = word(t, i, "p.o. box")) || (e = word(t, i, "box"))) {
        for (f = e = spaces(t, e); digit(at(t, f)); f++) {}
        *weak = 3;
        return f > e && ends(t, f) ? f : 0;
    }
    /* Suite 100, 123 Main St */
    if (letter(at(t, i)) && (e = unit(t, i))) {
        f = at(t, e) == ',' ? spaces(t, e + 1) : e;
        int w;
        return f > e && digit(at(t, f)) && (g = street(t, f, &w)) ? (*weak = w, g) : 0;
    }

    BOOL spelled = NO;
    if (digit(at(t, i))) {
        for (e = i; digit(at(t, e)); e++) {}
        if (e - i > 6) return 0;
        if (letter(at(t, e)) && ends(t, e + 1)) e++;
        else if (dash(at(t, e)) && digit(at(t, e + 1)))
            for (e++; digit(at(t, e)); e++) {}
        if (!ends(t, e)) {
            /* 5th and Main */
            int n;
            if (!(e = month_day(t, i, &n, NULL)) || !(f = word(t, e, " and")) || !capital(t, g = spaces(t, f))) return 0;
            *weak = 3;
            return name_word(t, g);
        }
        if (at(t, e) == ' ' && at(t, e + 1) == '1' && at(t, e + 2) == '/' && at(t, e + 3) == '2') e += 4;
        f = at(t, e) == ',' ? e + 1 : e;
        if (at(t, f) != ' ') return 0;
        f = spaces(t, f);
        /* 10 rue de Rivoli */
        if ((g = word_of(t, f, french, NULL)) && at(t, g) == ' ') {
            NSInteger last = 0;
            for (int k = 0; k < 6; k++) {
                NSInteger w = spaces(t, g), x = name_word(t, w);
                if (x == w) break;
                g = x;
                if (capital(t, w) || (at(t, w + 1) == '\'' && upper(at(t, w + 2)))) last = x;
                else if (last && x - w > 3) break;
                if (at(t, g) != ' ') break;
            }
            if (last) return last;
        }
        if (at(t, e) == ',') return 0;
        e = f;
    } else if ((e = word_of(t, i, numbers, NULL)) && at(t, e) == ' ') {
        spelled = YES;
        e = spaces(t, e);
    } else if (capital(t, i)) {
        /* the number after the name: Hauptstraße 5, Via Roma 1; or no number: Main Street, Boston, MA */
        NSInteger w = i;
        BOOL german = NO, latin = word_of(t, i, before_number, NULL) != 0;
        for (int k = 0; k < 5; k++) {
            NSInteger x = name_word(t, w);
            if (k == 0 && at(t, x) == '/' && x == w + 1) x++;
            if (x == w) return 0;
            NSInteger bare = at(t, x - 1) == '.' ? x - 1 : x;
            for (const char *const *s = (const char *const[]){ "strasse", "stra\xdf" "e", "str", "platz", "weg", "allee", "gasse", NULL }; *s; s++) {
                NSInteger len = (NSInteger)strlen(*s);
                if (bare - w <= len && strcmp(*s, "stra\xdf" "e") && strcmp(*s, "strasse")) continue;
                BOOL same = bare - w >= len;
                for (NSInteger j = 0; same && j < len; j++) same = low(t, bare - len + j) == (unichar)(unsigned char)(*s)[j];
                if (same) german = YES;
            }
            if (at(t, x) == '.' && german) x++;
            NSInteger n = at(t, x) == ',' && latin ? x + 1 : x;
            BOOL typed = word_of(t, w, strong_streets, NULL) != 0;
            if (at(t, n) != ' ') return typed && k && (*weak = 3) ? x : 0;
            n = spaces(t, n);
            if (digit(at(t, n)) && k + german > 0) {
                for (e = n; digit(at(t, e)); e++) {}
                if (letter(at(t, e)) && ends(t, e + 1)) e++;
                if (!ends(t, e) || e - n > 5) return 0;
                if (!german) *weak = low(t, i) == 'c' && latin ? 0 : latin || typed ? 1 : 2;
                return e;
            }
            w = n;
        }
        return 0;
    } else {
        return 0;
    }

    /* 123 Main Street: up to three words and what kind of street it is */
    NSInteger w = e, kind_end = 0, plain = 0;
    int ended = 0;
    int kind = 0, words = 0;
    for (; words < 6; words++) {
        NSInteger x = name_word(t, w);
        if (x == w) break;
        BOOL first = !words && !word_of(t, w, (const char *const[]){ "highway", "hwy", "route", "avenue", NULL }, NULL);
        if (!first && word_of(t, w, strong_streets, NULL)) kind = 1;
        else if (!first && word_of(t, w, weak_streets, NULL)) kind = 2;
        else if (!first && word_of(t, w, other_streets, NULL)) kind = 3;
        else kind = 0;
        if (word(t, w, "and") && words) break;
        if (kind) {
            BOOL capitals = capital(t, e);
            /* (lower-case words only when it's short: "12 oak street", not "5 people on the street") */
            if ((words > 1 && !capitals) || words > 4) return 0;
            if (at(t, x) == '.' && at(t, x + 1) != ' ' && !wordly(at(t, x + 1)) && x - w <= 4) x++;
            kind_end = x;
            ended = kind;
            if (kind == 1) break;
        }
        plain = x;
        if (at(t, x) != ' ') break;
        w = spaces(t, x);
    }
    if (kind_end) {
        /* Avenue of the Americas, Highway 1 */
        e = kind_end;
        if (at(t, e) == '.' && e - w <= 4 && at(t, e - 1) != '.') e++;
        if (words == 0 && at(t, e) == ' ') {
            NSInteger x = spaces(t, e);
            if ((f = word(t, x, "of the")) || (f = word(t, x, "of"))) x = spaces(t, f);
            f = name_word(t, x);
            if (f == x) return 0;
            e = f;
        }
        if (at(t, e) == ' ' && (f = word_of(t, spaces(t, e), directions, NULL)) && upper(at(t, spaces(t, e)))) e = f;
        *weak = ended == 3 ? 2 : ended == 1 && !spelled ? 0 : 1;
    } else {
        if (!plain || !capital(t, e)) return 0;
        e = plain;
        *weak = 2;
    }
    /* what's in it: ", Suite 5", " Apt 4", "\nSuite 5" */
    for (int k = 0; k < 2; k++) {
        f = e;
        if (at(t, f) == ',') f++;
        g = at(t, f) == '\n' ? f + 1 : spaces(t, f);
        if (g > e && (f = unit(t, g))) e = f;
    }
    return e;
}

static const struct { const char *code, *name; int kind; } states[] = { /* 1: also a word, 2: elsewhere than in the US */
    { "al", "alabama", 1 }, { "ak", "alaska", 0 }, { "az", "arizona", 0 }, { "ar", "arkansas", 0 }, { "ca", "california", 0 }, { "co", "colorado", 0 },
    { "ct", "connecticut", 0 }, { "de", "delaware", 1 }, { "dc", "d.c.", 0 }, { "fl", "florida", 0 }, { "ga", "georgia", 0 }, { "hi", "hawaii", 0 },
    { "id", "idaho", 1 }, { "il", "illinois", 1 }, { "in", "indiana", 1 }, { "ia", "iowa", 0 }, { "ks", "kansas", 0 }, { "ky", "kentucky", 0 },
    { "la", "louisiana", 1 }, { "me", "maine", 1 }, { "md", "maryland", 0 }, { "ma", "massachusetts", 0 }, { "mi", "michigan", 1 }, { "mn", "minnesota", 0 },
    { "ms", "mississippi", 0 }, { "mo", "missouri", 0 }, { "mt", "montana", 0 }, { "ne", "nebraska", 1 }, { "nv", "nevada", 0 }, { "nh", "new hampshire", 0 },
    { "nj", "new jersey", 0 }, { "nm", "new mexico", 0 }, { "ny", "new york", 0 }, { "nc", "north carolina", 0 }, { "nd", "north dakota", 0 }, { "oh", "ohio", 0 },
    { "ok", "oklahoma", 1 }, { "or", "oregon", 1 }, { "pa", "pennsylvania", 0 }, { "ri", "rhode island", 0 }, { "sc", "south carolina", 0 },
    { "sd", "south dakota", 0 }, { "tn", "tennessee", 0 }, { "tx", "texas", 0 }, { "ut", "utah", 0 }, { "vt", "vermont", 0 }, { "va", "virginia", 1 },
    { "wa", "washington", 0 }, { "wv", "west virginia", 0 }, { "wi", "wisconsin", 0 }, { "wy", "wyoming", 0 }, { "pr", "puerto rico", 0 },
    { "ab", "alberta", 2 }, { "bc", "british columbia", 2 }, { "mb", "manitoba", 2 }, { "nb", "new brunswick", 2 }, { "nl", "newfoundland and labrador", 2 },
    { "ns", "nova scotia", 2 }, { "on", "ontario", 2 }, { "pe", "prince edward island", 2 }, { "qc", "quebec", 2 }, { "sk", "saskatchewan", 2 },
    { "nsw", "new south wales", 2 }, { "vic", "victoria", 2 }, { "qld", "queensland", 2 }, { "tas", "tasmania", 2 }, { "act", "", 2 }, { "nt", "", 2 },
};

static NSInteger
state(const Text *t, NSInteger i, int *kind)
{
    NSInteger e;
    for (size_t k = 0; k < sizeof states / sizeof *states; k++) {
        BOOL full = NO;
        if ((e = word(t, i, states[k].code)) || (states[k].name[0] && (e = word(t, i, states[k].name)) && (full = YES))) {
            *kind = full && states[k].kind == 1 ? 0 : states[k].kind;
            return e;
        }
    }
    return 0;
}

/* 95014, 62701-1234, K1A 0A9, SW1A 2AA, 2000: 'u'S, 'c'anada, 'b'ritish, 'f'our figures */
static NSInteger
postal_code(const Text *t, NSInteger i, int *kind)
{
    NSInteger e = i;
    while (digit(at(t, e))) e++;
    if (e > i) {
        if (!ends(t, e)) return 0;
        *kind = e - i == 5 ? 'u' : e - i == 4 ? 'f' : e - i == 6 ? 's' : 0;
        if (e - i == 5 && at(t, e) == '-' && digit(at(t, e + 1)) && digit(at(t, e + 4)) && ends(t, e + 5)) e += 5;
        return *kind ? e : 0;
    }
    unichar a = at(t, i);
    if (!letter(a) || a >= 0x80) return 0;
    if (digit(at(t, i + 1)) && letter(at(t, i + 2)) && digit(at(t, i + 3 + (at(t, i + 3) == ' '))) && letter(at(t, i + 4 + (at(t, i + 3) == ' '))) &&
        digit(at(t, i + 5 + (at(t, i + 3) == ' '))) && ends(t, i + 6 + (at(t, i + 3) == ' '))) {
        *kind = 'c';
        return i + 6 + (at(t, i + 3) == ' ');
    }
    for (e = i; letter(at(t, e)) && e - i < 2; e++) {}
    if (!digit(at(t, e))) return 0;
    for (NSInteger k = 0; (digit(at(t, e)) || letter(at(t, e))) && k < 2; e++, k++) {}
    if (at(t, e) != ' ' || !digit(at(t, e + 1)) || !letter(at(t, e + 2)) || !letter(at(t, e + 3)) || !ends(t, e + 4)) return 0;
    *kind = 'b';
    return e + 4;
}

static NSInteger
country(const Text *t, NSInteger i, const char **code)
{
    static const struct { const char *name, *code; } countries[] = {
        { "united states of america", "US" }, { "united states", "US" }, { "usa", "US" }, { "u.s.a", "US" }, { "us", "US" }, { "canada", "CA" }, { "united kingdom", "GB" },
        { "uk", "GB" }, { "england", "GB" }, { "scotland", "GB" }, { "wales", "GB" }, { "great britain", "GB" }, { "ireland", "IE" }, { "australia", "AU" },
        { "new zealand", "NZ" }, { "germany", "DE" }, { "deutschland", "DE" }, { "france", "FR" }, { "italy", "IT" }, { "italia", "IT" }, { "spain", "ES" },
        { "espa\xf1" "a", "ES" }, { "portugal", "PT" }, { "netherlands", "NL" }, { "the netherlands", "NL" }, { "belgium", "BE" }, { "switzerland", "CH" },
        { "schweiz", "CH" }, { "austria", "AT" }, { "sweden", "SE" }, { "norway", "NO" }, { "denmark", "DK" }, { "finland", "FI" }, { "poland", "PL" },
        { "japan", "JP" }, { "china", "CN" }, { "india", "IN" }, { "singapore", "SG" }, { "mexico", "MX" }, { "brazil", "BR" }, { "south africa", "ZA" }, { "israel", "IL" },
    };
    if (!capital(t, i)) return 0;
    for (size_t k = 0; k < sizeof countries / sizeof *countries; k++) {
        NSInteger e = word(t, i, countries[k].name);
        if (e) {
            *code = countries[k].code;
            return e;
        }
    }
    return 0;
}

/* The cities that are known without a postal code beside them, or after a street. */
static BOOL
known_city(const Text *t, NSInteger i, NSInteger end)
{
    static const char *const cities[] = { "new york", "los angeles", "chicago", "houston", "phoenix", "philadelphia", "san antonio", "san diego", "dallas",
        "san jose", "austin", "jacksonville", "fort worth", "columbus", "charlotte", "san francisco", "seattle", "denver", "washington", "boston", "el paso",
        "nashville", "las vegas", "memphis", "louisville", "baltimore", "milwaukee", "albuquerque", "tucson", "fresno", "mesa", "sacramento", "atlanta",
        "kansas city", "colorado springs", "miami", "raleigh", "long beach", "oakland", "minneapolis", "arlington", "tampa", "wichita", "cleveland",
        "bakersfield", "aurora", "anaheim", "honolulu", "santa ana", "riverside", "corpus christi", "stockton", "st. paul", "st. louis", "cincinnati",
        "pittsburgh", "greensboro", "anchorage", "plano", "orlando", "newark", "toledo", "durham", "jersey city", "scottsdale", "spokane", "tacoma",
        "des moines", "salt lake city", "buffalo", "rochester", "madison", "berkeley", "palo alto", "mountain view", "sunnyvale", "santa clara", "springfield",
        "manchester", "redwood city", "cupertino", "portland", "london", "leeds", "birmingham", "edinburgh", "glasgow", "dublin", "toronto", "ottawa",
        "vancouver", "montreal", "sydney", "melbourne", "auckland", "tokyo", "paris", "berlin", "m\xfcnchen", "hamburg", "wien", "z\xfcrich", "roma", "milano",
        "madrid", "barcelona", "amsterdam", NULL };
    return word_of(t, i, cities, NULL) == end;
}

typedef struct {
    NSInteger end;
    NSRange city, state, zip, country;
    const char *code;
    int state_kind, zip_kind;
    BOOL comma;
} Place;

static NSInteger
gap(const Text *t, NSInteger i, BOOL lines, BOOL *comma)
{
    NSInteger f = i;
    if (comma) *comma = NO;
    if (at(t, f) == ',') {
        f++;
        if (comma) *comma = YES;
    }
    f = spaces(t, f);
    if (lines && at(t, f) == '\n') f = spaces(t, f + 1);
    return f > i ? f : 0;
}

/* A city and the state, postal code and country after it. */
static NSInteger
locality(const Text *t, NSInteger i, BOOL after_street, BOOL lines, Place *p)
{
    memset(p, 0, sizeof *p);
    NSInteger e, f, g;
    int kind;
    /* 10117 Berlin */
    if (after_street && digit(at(t, i)) && (e = postal_code(t, i, &kind)) && (kind == 'u' || kind == 'f') && at(t, e) == ' ') {
        NSInteger w = spaces(t, e), last = 0;
        for (int k = 0; k < 3 && capital(t, w); k++) {
            NSInteger x = name_word(t, w);
            if (x == w) break;
            last = x;
            if (at(t, x) != ' ') break;
            w = spaces(t, x);
        }
        if (last) {
            p->zip = NSMakeRange((NSUInteger)i, (NSUInteger)(e - i));
            p->city = NSMakeRange((NSUInteger)spaces(t, e), (NSUInteger)(last - spaces(t, e)));
            p->zip_kind = kind;
            p->end = last;
        }
    }
    /* Singapore 238801 */
    if (!p->end && after_street && (e = word(t, i, "singapore")) && at(t, e) == ' ' && (f = postal_code(t, spaces(t, e), &kind)) && kind == 's') {
        p->country = NSMakeRange((NSUInteger)i, (NSUInteger)(e - i));
        p->code = "SG";
        p->zip = NSMakeRange((NSUInteger)spaces(t, e), (NSUInteger)(f - spaces(t, e)));
        return p->end = f;
    }
    if (!p->end) {
        static const char *const not_cities[] = { "in", "at", "from", "the", "to", "of", "and", "near", "visit", "for", "on", NULL };
        if (!letter(at(t, i)) || word_of(t, i, not_cities, NULL)) return 0;
        if (!after_street && !capital(t, i)) return 0;
        NSInteger w = i, city = 0;
        for (int k = 0; k < 4 && !p->end; k++) {
            NSInteger x = name_word(t, w);
            if (x == w || digit(at(t, w))) break;
            if (!after_street && !capital(t, w)) break;
            city = x;
            BOOL comma;
            if ((g = gap(t, x, lines, &comma))) {
                int sk = 0, zk = 0;
                NSInteger s = state(t, g, &sk), z = 0;
                if (s && after_street && !comma && !upper(at(t, g + 1)) && !upper(at(t, g))) s = 0;
                if (s) {
                    BOOL more;
                    NSInteger zg = gap(t, s, lines, &more);
                    if (zg && (z = postal_code(t, zg, &zk)) && !(zk == 'u' || zk == 'c' || zk == 'f')) z = 0;
                    if (zk == 'f' && sk != 2) z = 0;
                    BOOL shout = upper(at(t, g)) && (s - g < 4 ? upper(at(t, g + 1)) : YES);
                    BOOL good = after_street;
                    if (!after_street) {
                        good = shout && (comma || (sk == 2 && z));
                        if (sk == 1) good = NO;
                        if (sk == 2 && !z) good = NO;
                        if (!z && !known_city(t, i, x)) good = NO;
                    }
                    if (good) {
                        p->city = NSMakeRange((NSUInteger)i, (NSUInteger)(x - i));
                        p->state = NSMakeRange((NSUInteger)g, (NSUInteger)(s - g));
                        p->state_kind = sk;
                        p->comma = comma;
                        if (z) {
                            p->zip = NSMakeRange((NSUInteger)zg, (NSUInteger)(z - zg));
                            p->zip_kind = zk;
                        }
                        p->end = z ?: s;
                        if (!z && at(t, s) == '.' && at(t, s - 1) != '.') p->end++;
                        break;
                    }
                }
                if (after_street && (z = postal_code(t, g, &zk)) && (zk == 'b' || zk == 'f' || zk == 's')) {
                    p->city = NSMakeRange((NSUInteger)i, (NSUInteger)(x - i));
                    p->zip = NSMakeRange((NSUInteger)g, (NSUInteger)(z - g));
                    p->zip_kind = zk;
                    if (zk == 'b') p->code = "GB";
                    p->end = z;
                    break;
                }
            }
            if (at(t, x) != ' ') break;
            w = spaces(t, x);
        }
        /* a city alone after the street */
        if (!p->end && after_street && city && capital(t, i)) {
            NSInteger last = 0;
            w = i;
            for (int k = 0; k < 3 && capital(t, w); k++) {
                NSInteger x = name_word(t, w);
                if (digit(at(t, w)) || x == w) break;
                last = x;
                if (at(t, x) != ' ') break;
                w = spaces(t, x);
            }
            const char *code;
            if (last && !country(t, i, &code) && known_city(t, i, last)) {
                p->city = NSMakeRange((NSUInteger)i, (NSUInteger)(last - i));
                p->end = last;
            }
        }
    }
    if (!p->end) return 0;
    const char *code = NULL;
    if ((f = gap(t, p->end, lines, NULL)) && (e = country(t, f, &code))) {
        p->country = NSMakeRange((NSUInteger)f, (NSUInteger)(e - f));
        p->code = code;
        p->end = e;
    }
    return p->end;
}

static NSInteger
find_address(const Text *t, NSInteger i, NSMutableDictionary *found)
{
    int weak = 0;
    Place p, q;
    memset(&p, 0, sizeof p);
    NSInteger s = street(t, i, &weak), e = 0, f;
    if (s) {
        BOOL comma;
        if ((f = gap(t, s, YES, &comma))) {
            BOOL line = at(t, s) == '\n' || (comma && at(t, spaces(t, s + 1)) == '\n');
            if ((e = locality(t, f, YES, YES, &q))) {
                BOOL whole = q.state.length || q.zip.length;
                BOOL known = !weak || (weak == 1 && (whole || comma || line)) || (weak == 2 && (q.zip.length || (q.state.length && known_city(t, f, (NSInteger)NSMaxRange(q.city))))) || (weak == 3 && q.state.length);
                /* (a street and nothing between it and a word isn't a street and a city) */
                if (known && (whole || ((comma || line) && !q.zip.length))) p = q;
            }
        }
        e = p.end ?: s;
        if (!p.end && weak) s = 0;
    }
    if (!s) {
        if (digit(at(t, i)) || !(e = locality(t, i, NO, NO, &p))) return 0;
    }
    NSMutableDictionary *c = [NSMutableDictionary dictionary];
    NSString *(^text)(NSRange) = ^(NSRange r) { return [NSString stringWithCharacters:t->s + r.location length:r.length]; };
    if (s) c[NSTextCheckingStreetKey] = text(NSMakeRange((NSUInteger)i, (NSUInteger)(s - i)));
    if (p.city.length) c[NSTextCheckingCityKey] = text(p.city);
    if (p.state.length) c[NSTextCheckingStateKey] = text(p.state);
    if (p.zip.length) c[NSTextCheckingZIPKey] = text(p.zip);
    if (p.country.length) c[NSTextCheckingCountryKey] = text(p.country);
    found[@"components"] = c;
    if (p.code) found[@"regionCode"] = @(p.code);
    return e;
}

/* MARK: - All of them */

@implementation NSDataDetector (FinchFinder)

/* What there is of the types in text, in order and apart: each a dictionary with its type and
   range and, for a date, start, end, startZone, endZone, allDay, day (whether it names one),
   single (one word such as "Friday") and seconds; for an address, components and regionCode;
   for a flight, airline and flight. taken holds the ranges of what's been found already. */
+ (NSArray<NSDictionary *> *)_finchFind:(NSString *)string
                                  range:(NSRange)range
                                  types:(NSTextCheckingTypes)types
                                  taken:(NSIndexSet *)taken
                                    now:(NSDate *)date
                               timeZone:(NSTimeZone *)zone
{
    NSMutableArray *all = [NSMutableArray array];
    NSInteger n = (NSInteger)NSMaxRange(range);
    if (!range.length || !(types & (NSTextCheckingTypeDate | NSTextCheckingTypeAddress | NSTextCheckingTypeTransitInformation))) return all;
    unichar *s = malloc((size_t)n * 2 * sizeof(unichar)), *l = s ? s + n : NULL;
    if (!s) return all;
    [string getCharacters:s range:NSMakeRange(0, (NSUInteger)n)];
    for (NSInteger i = 0; i < n; i++) {
        unichar c = s[i];
        l[i] = c >= 'A' && c <= 'Z' ? c + 32 : c >= 0xc0 && c <= 0xde && c != 0xd7 ? c + 32 : c == 0x2019 ? '\'' : c == 0xa0 ? ' ' : c;
    }
    Text t = { s, l, n };
    Now now = { nil, date ?: [NSDate date], nil };

    for (NSInteger i = (NSInteger)range.location; i < n; i++) {
        @autoreleasepool {
            if (!(letter(s[i]) || digit(s[i])) || (i && wordly(s[i - 1])) || [taken containsIndex:(NSUInteger)i]) continue;
            NSInteger e = 0, from = i;
            NSMutableDictionary *found = [NSMutableDictionary dictionary];
            NSTextCheckingType type = 0;
            if ((types & NSTextCheckingTypeAddress) && (e = find_address(&t, i, found))) type = NSTextCheckingTypeAddress;
            if (!e && (types & NSTextCheckingTypeTransitInformation) && (e = find_flight(&t, i, found))) type = NSTextCheckingTypeTransitInformation;
            if (!e && (types & NSTextCheckingTypeDate)) {
                if (!now.calendar) {
                    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
                    if (zone) calendar.timeZone = zone;
                    now.calendar = [calendar retain];
                    now.today = [[calendar components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitWeekday | NSCalendarUnitHour |
                                                      NSCalendarUnitMinute
                                             fromDate:now.now] retain];
                }
                if ((e = find_date(&t, i, &now, found))) type = NSTextCheckingTypeDate;
            }
            if (e <= i) continue;
            NSNumber *later = found[@"from"];
            if (later) from = [later integerValue];
            NSRange r = NSMakeRange((NSUInteger)from, (NSUInteger)(e - from));
            if ([taken intersectsIndexesInRange:r]) continue;
            found[@"type"] = @(type);
            found[@"range"] = [NSValue valueWithRange:r];
            [all addObject:found];
            i = e - 1;
        }
    }
    [now.calendar release];
    [now.today release];
    free(s);
    return all;
}

@end
