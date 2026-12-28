/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* fp.h's numbers in decimal, 80-bit numbers in memory, and its few functions that libm doesn't have. */
#include "CarbonCore_Finch.h"

#include <ctype.h>
#include <math.h>

enum { kDigits = SIGDIGLEN };

static void
set_text(decimal *d, const char *text, size_t length)
{
    d->sig.length = (unsigned char)length;
    memcpy(d->sig.text, text, length);
}

/* The digits of a number that's rounded as a style says; ties go to the even digit. */
void
num2dec(const decform *f, double_t x, decimal *d)
{
    char text[400];
    memset(d, 0, sizeof *d);
    d->sgn = signbit(x) != 0;
    x = fabs(x);
    if (isinf(x) || isnan(x)) {
        set_text(d, isinf(x) ? "I" : "N4000", isinf(x) ? 1 : 5);
        return;
    }
    if (x == 0) {
        set_text(d, "0", 1);
        return;
    }
    int digits = f->digits;
    if (f->style == FIXEDDECIMAL) {
        int whole = (int)floor(log10(x)) + 1; /* (it may be one off, so there's a digit to spare) */
        if (whole + digits < kDigits) {
            int length;
            if (digits >= 0) {
                length = snprintf(text, sizeof text, "%.*f", digits, x);
                char *point = strchr(text, '.');
                if (point) {
                    memmove(point, point + 1, strlen(point));
                    length--;
                }
            } else { /* rounded before the point: by its digits there, and what's left of them */
                double unit = pow(10, -digits);
                length = snprintf(text, sizeof text, "%.0f", rint(x / unit));
            }
            const char *start = text;
            while (length > 1 && *start == '0')
                start++, length--;
            if (length <= kDigits) {
                d->exp = (short)-digits;
                set_text(d, start, (size_t)length);
                return;
            }
        }
        digits = kDigits;
    }
    digits = digits < 1 ? 1 : digits > kDigits ? kDigits : digits;
    snprintf(text, sizeof text, "%.*e", digits - 1, x);
    char *e = strchr(text, 'e');
    int exponent = atoi(e + 1);
    *e = 0;
    if (text[1] == '.')
        memmove(text + 1, text + 2, strlen(text + 2) + 1);
    d->exp = (short)(exponent - (digits - 1));
    set_text(d, text, (size_t)digits);
}

double_t
dec2num(const decimal *d)
{
    size_t length = d->sig.length < kDigits ? d->sig.length : kDigits;
    char first = length ? (char)d->sig.text[0] : '0';
    double value;
    if (first == 'I') {
        value = INFINITY;
    } else if (first == 'N') {
        value = NAN;
    } else {
        char text[kDigits + 16];
        snprintf(text, sizeof text, "%.*se%d", (int)length, d->sig.text, d->exp);
        value = strtod(text, NULL);
    }
    return copysign(value, d->sgn ? -1 : 1);
}

float dec2f(const decimal *d) { return (float)dec2num(d); }

short
dec2s(const decimal *d)
{
    double value = rint(dec2num(d));
    return value >= SHRT_MIN && value <= SHRT_MAX ? (short)value : SHRT_MIN;
}

/* (a long here has 32 bits' worth; what isn't a number, or endless, is 2^31, and what doesn't fit is -2^31) */
long
dec2l(const decimal *d)
{
    double value = dec2num(d);
    if (isnan(value) || isinf(value))
        return d->sig.text[0] == 'I' || d->sig.text[0] == 'N' ? 0x80000000L : INT_MIN;
    value = rint(value);
    return value >= INT_MIN && value <= INT_MAX ? (long)value : INT_MIN;
}

void
dec2str(const decform *f, const decimal *d, char *s)
{
    size_t length = d->sig.length < kDigits ? d->sig.length : kDigits;
    const char *text = (const char *)d->sig.text;
    char out[2 * DECSTROUTLEN + 2 * kDigits + 16], *at = out;
    if (d->sgn)
        *at++ = '-';
    else if (f->style == FLOATDECIMAL)
        *at++ = ' ';
    if (length && text[0] == 'I') {
        strcpy(at, "INF");
    } else if (length && text[0] == 'N') { /* the number's low byte is what kind it is */
        char code[5] = "";
        memcpy(code, text + 1, length > 5 ? 4 : length - 1);
        sprintf(at, "NAN(%03d)", (int)(strtol(code, NULL, 16) & 0xff));
    } else {
        while (length > 1 && *text == '0')
            text++, length--;
        bool zero = !length || *text == '0';
        if (f->style == FLOATDECIMAL) {
            int digits = f->digits < (int)length ? (int)length : f->digits, exponent = zero ? 0 : d->exp + (int)length - 1;
            if (digits > DECSTROUTLEN) {
                strcpy(s, "?");
                return;
            }
            *at++ = zero ? '0' : *text;
            if (digits > 1)
                *at++ = '.';
            for (int i = 1; i < digits; i++)
                *at++ = i < (int)length ? text[i] : '0';
            sprintf(at, "e%+d", exponent);
        } else {
            int whole = (int)length + d->exp, after = d->exp < 0 ? -d->exp : 0; /* digits before and after the point */
            if (after < f->digits)
                after = f->digits;
            if (zero && d->exp > 0)
                whole = 1;
            if ((whole > 0 ? whole : 1) + after > DECSTROUTLEN) {
                strcpy(s, "?");
                return;
            }
            if (whole <= 0)
                *at++ = '0';
            for (int i = 0; i < whole; i++)
                *at++ = i < (int)length ? text[i] : '0';
            if (after)
                *at++ = '.';
            for (int i = 0; i < after; i++) {
                int from = whole + i;
                *at++ = from >= 0 && from < (int)length ? text[from] : '0';
            }
            *at = 0;
        }
    }
    if (strlen(out) > DECSTROUTLEN)
        strcpy(s, "?");
    else
        strcpy(s, out);
}

/* Read a number from s + *ix; *ix moves past it, and *vp says whether more characters could still go on with it. */
void
str2dec(const char *s, short *ix, decimal *d, short *vp)
{
    const char *start = s + *ix, *at = start;
    memset(d, 0, sizeof *d);
    while (*at == ' ' || *at == '\t')
        at++;
    if (*at == '+' || *at == '-')
        d->sgn = *at++ == '-';
    *vp = 0;
    if (!strncasecmp(at, "inf", 3)) {
        set_text(d, "I", 1);
        at += 3;
    } else if (!strncasecmp(at, "nan", 3)) {
        set_text(d, "N4000", 5);
        at += 3;
        char *end;
        if (*at == '(' && !at[1])
            *vp = 1;
        if (*at == '(' && isdigit((unsigned char)at[1])) {
            long code = strtol(at + 1, &end, 10);
            if (*end == ')') {
                char text[8];
                snprintf(text, sizeof text, "N40%02lX", (unsigned long)code & 0xff);
                set_text(d, text, 5);
                at = end + 1;
            } else if (!*end) {
                *vp = 1;
            }
        }
    } else {
        char digits[kDigits + 1];
        int length = 0, exponent = 0;
        bool any = false, point = false, more = false, up = false;
        for (;; at++) {
            if (*at == '.' && !point) {
                point = true;
                continue;
            }
            if (!isdigit((unsigned char)*at))
                break;
            any = true;
            exponent -= point;
            if (!length && *at == '0')
                continue;
            if (length < kDigits) {
                digits[length++] = *at;
            } else { /* what doesn't go in, rounds */
                if (!more)
                    up = *at >= '5';
                more = true;
                exponent++;
            }
        }
        if (!any) {
            *vp = !*at;
            set_text(d, "N0011", 5);
            return;
        }
        for (int i = length - 1; up && i >= 0; i--) {
            up = digits[i] == '9';
            digits[i] = up ? '0' : (char)(digits[i] + 1);
        }
        bool carried = up;
        if (up) {
            memset(digits, '0', kDigits);
            digits[0] = '1';
            exponent++;
        }
        const char *e = at;
        if (*e == 'e' || *e == 'E') {
            e++;
            int sign = *e == '-' ? -1 : 1;
            if (*e == '+' || *e == '-')
                e++;
            if (isdigit((unsigned char)*e)) {
                long value = 0;
                for (; isdigit((unsigned char)*e); e++)
                    value = value < 100000 ? value * 10 + (*e - '0') : value;
                value = value * sign + exponent;
                exponent = (int)(value > SHRT_MAX ? SHRT_MAX : value < SHRT_MIN ? SHRT_MIN : value);
                at = e;
            } else if (!*e) {
                *vp = 1; /* an exponent may still come */
            }
        }
        if (!length) {
            set_text(d, "0", 1);
            exponent = 0;
        } else {
            while (!carried && length > 1 && digits[length - 1] == '0') /* (no zeros at the end) */
                length--, exponent++;
            set_text(d, digits, (size_t)length);
        }
        d->exp = (short)exponent;
    }
    *ix = (short)(*ix + (at - start));
    if (!*at)
        *vp = 1;
}

void num2decl(const decform *f, long double x, decimal *d) { num2dec(f, (double_t)x, d); } /* (a long double is a double on arm64) */
long double dec2numl(const decimal *d) { return dec2num(d); }

void
ldtox80(const long double *x, extended80 *x80)
{
    UInt8 *out = (UInt8 *)x80;
    double value = (double)*x;
    UInt16 top = signbit(value) ? 0x8000 : 0;
    UInt64 fraction = 0;
    if (isnan(value)) {
        top |= 0x7fff;
        fraction = 0x4000000000000000;
    } else if (isinf(value)) {
        top |= 0x7fff;
    } else if (value != 0) {
        int exponent;
        fraction = (UInt64)ldexp(frexp(fabs(value), &exponent), 64);
        top |= (UInt16)(exponent + 16382);
    }
    out[0] = (UInt8)(top >> 8), out[1] = (UInt8)top;
    for (int i = 0; i < 8; i++)
        out[2 + i] = (UInt8)(fraction >> (56 - 8 * i));
}

void
x80told(const extended80 *x80, long double *x)
{
    const UInt8 *in = (const UInt8 *)x80;
    int exponent = (in[0] & 0x7f) << 8 | in[1];
    UInt64 fraction = 0;
    for (int i = 0; i < 8; i++)
        fraction = fraction << 8 | in[2 + i];
    double value = exponent == 0x7fff ? fraction << 1 ? NAN : INFINITY : ldexp((double)fraction, exponent - 16383 - 63);
    *x = copysign(value, in[0] & 0x80 ? -1 : 1);
}

double
compound(double rate, double periods)
{
    return rate < -1 ? NAN : exp(periods * log1p(rate));
}

double
annuity(double rate, double periods)
{
    if (rate == 0)
        return periods;
    return rate < -1 ? NAN : -expm1(-periods * log1p(rate)) / rate;
}

/* Lehmer's generator, as the header says: 7^5 x, modulo 2^31 - 1. */
double_t randomx(double_t *x) { return *x = fmod(16807 * *x, 2147483647); }
relop relation(double_t x, double_t y) { return x > y ? GREATERTHAN : x < y ? LESSTHAN : x == y ? EQUALTO : UNORDERED; }
relop relationl(long double x, long double y) { return relation((double_t)x, (double_t)y); }
