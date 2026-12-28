/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The cases of finch-coreimage-barcode-test. */

/* QR */
for (NSString *level in @[ @"L", @"M", @"Q", @"H" ])
	code(@"CIQRCodeGenerator", latin(@"hello"), @{ @"CorrectionLevel": level }, level, YES);
code(@"CIQRCodeGenerator", latin(@"0123456789"), nil, @"digits", YES);
code(@"CIQRCodeGenerator", latin(@"HELLO WORLD $1.50"), nil, @"capitals", YES);
code(@"CIQRCodeGenerator", latin(@"12345678901234567890abc"), nil, @"digits, then letters", YES);
code(@"CIQRCodeGenerator", latin(@"https://EXAMPLE.ORG/0123456789012345"), nil, @"mixed", YES);
code(@"CIQRCodeGenerator", [@"gr\u00fc\u00dfe \u65e5\u672c" dataUsingEncoding:NSUTF8StringEncoding], nil, @"UTF-8", YES);
code(@"CIQRCodeGenerator", [NSData data], nil, @"nothing", NO);
for (NSUInteger n = 1; n < 3100; n += 1 + n / 9)
	for (NSString *level in @[ @"L", @"M", @"Q", @"H" ])
		code(@"CIQRCodeGenerator", text(n, @"The quick brown fox, "), @{ @"CorrectionLevel": level }, [NSString stringWithFormat:@"%lu %@", n, level], NO);

/* Code 128 */
code(@"CICode128BarcodeGenerator", latin(@"hello"), @{ @"BarcodeHeight": @1, @"QuietSpace": @2 }, @"letters", YES);
code(@"CICode128BarcodeGenerator", latin(@"hello"), nil, @"as it is", NO);
for (NSString *s in @[ @"1", @"12", @"123", @"1234", @"12345", @"123456", @"a12", @"a123", @"a1234", @"a12345", @"a123456", @"12a", @"123a", @"1234a", @"12345a", @"123456a", @"a1234b", @"a12345b", @"a123456b", @"a1234567b", @"HELLO\t1", @"\n\n", @"ab\ncd\n12", @"\001ab" ])
	code(@"CICode128BarcodeGenerator", latin(s), @{ @"BarcodeHeight": @1, @"QuietSpace": @0 }, [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet], YES);
code(@"CICode128BarcodeGenerator", latin(@"\u00e9t\u00e9"), nil, @"accents", NO);
code(@"CICode128BarcodeGenerator", [NSData data], nil, @"nothing", NO);

/* Aztec */
code(@"CIAztecCodeGenerator", latin(@"hello"), nil, @"letters", YES);
code(@"CIAztecCodeGenerator", latin(@"hello"), @{ @"CompactStyle": @NO }, @"full", YES);
code(@"CIAztecCodeGenerator", latin(@"hello"), @{ @"Layers": @3 }, @"3 layers", YES);
code(@"CIAztecCodeGenerator", latin(@"hello"), @{ @"Layers": @3, @"CompactStyle": @YES }, @"3 layers, compact", YES);
code(@"CIAztecCodeGenerator", latin(@"hello"), @{ @"CorrectionLevel": @90 }, @"90%", YES);
code(@"CIAztecCodeGenerator", [NSData data], nil, @"nothing", NO);
for (NSString *s in @[ @"HELLO", @"Hello, World. 123", @"12,345.67", @"a: b; c! (D)", @"UPPER lower UPPER", @"\r\n. , : ", @"\001\002\003", @"x\u00e9y", @"\u00e9\u00e8\u00ea\u00eb", @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", @"http://www.example.com/path?q=1" ])
	code(@"CIAztecCodeGenerator", latin(s), nil, [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet], YES);
for (NSUInteger n = 1; n < 1900; n += 1 + n / 8)
	code(@"CIAztecCodeGenerator", text(n, @"The quick brown fox, "), nil, [NSString stringWithFormat:@"%lu", n], NO);

/* PDF417 */
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), nil, @"letters", YES);
code(@"CIPDF417BarcodeGenerator", [NSData data], nil, @"nothing", NO);
for (int mode = 0; mode <= 3; mode++)
	code(@"CIPDF417BarcodeGenerator", latin(@"12345678901234567890"), @{ @"CompactionMode": @(mode) }, [NSString stringWithFormat:@"digits, mode %d", mode], YES);
for (int level = 0; level <= 8; level++)
	code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"CorrectionLevel": @(level) }, [NSString stringWithFormat:@"level %d", level], level < 3);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"CompactStyle": @YES }, @"compact", YES);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"AlwaysSpecifyCompaction": @YES }, @"compaction said", YES);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"DataColumns": @4 }, @"4 columns", YES);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"Rows": @8 }, @"8 rows", YES);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"DataColumns": @5, @"Rows": @8 }, @"5 by 8", NO);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"PreferredAspectRatio": @6 }, @"aspect 6", NO);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"PreferredAspectRatio": @0.5 }, @"aspect .5", NO);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"MinWidth": @200 }, @"200 wide", NO);
code(@"CIPDF417BarcodeGenerator", latin(@"hello"), @{ @"MaxHeight": @20 }, @"20 high", NO);
for (NSString *s in @[ @"HELLO", @"Hello, World. 123", @"12,345.67", @"UPPER lower UPPER", @"a;b;c;d!!", @"\001\002\003", @"x\u00e9y", @"abc\u00e9\u00e8\u00ea\u00eb\u00ec\u00ed", @"abc12345678901234567890def", @"a\u00e9", @"ab\u00e9", @"abcd\u00e9", @"\u00e9abc", @"\u00e9abcd", @"\u00e9abcdefg", @"hello\u00e9", @"hello\u00e9hello", @"hello\u00e9\u00e9hello", @"\u00e9 12345", @"abc", @"abcd", @"ab12", @"1234567890123", @"123456789012", @"a1234567890123", @"\u00e91234567890123a",  @"\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9\u00e9", @"a,b,c,D,E,F;g", @"A1B2c3", @"!!!!!!", @"a!A!1!", @"x  yz 12-3", @"http://www.example.com/path?q=1" ])
	code(@"CIPDF417BarcodeGenerator", latin(s), nil, [s stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet], YES);
for (NSUInteger n = 1; n < 1700; n += 1 + n / 8)
	code(@"CIPDF417BarcodeGenerator", text(n, @"The quick brown fox, "), nil, [NSString stringWithFormat:@"%lu", n], NO);
/* sizes, which are the image's, and what's out of their ranges */
for (NSString *key in @[ @"MinWidth", @"MaxWidth", @"MinHeight", @"MaxHeight", @"DataColumns", @"Rows", @"CorrectionLevel", @"CompactionMode", @"PreferredAspectRatio" ])
	for (NSNumber *v in @[ @-1, @0, @1, @3, @30, @31, @56, @57, @90, @91, @100, @274, @275, @500, @583, @584 ])
		for (NSNumber *compact in @[ @NO, @YES ]) {
			/* macOS lets these have more than the 928 codewords a code can count, which nothing can read; Finch doesn't */
			if (([key isEqual:@"Rows"] && v.intValue > 31 && v.intValue <= 90) || ([key isEqual:@"MinHeight"] && v.intValue == 274))
				continue;
			code(@"CIPDF417BarcodeGenerator", latin(@"hello there, world. 12345"), @{ key: v, @"CompactStyle": compact }, [NSString stringWithFormat:@"%@ %@%@", key, v, compact.boolValue ? @", compact" : @""], NO);
		}
for (NSString *key in @[ @"QuietSpace", @"BarcodeHeight" ])
	for (NSNumber *v in @[ @-1, @0, @1, @2.4, @2.7, @100, @101, @500, @501 ])
		code(@"CICode128BarcodeGenerator", latin(@"hello"), @{ key: v }, [NSString stringWithFormat:@"%@ %@", key, v], NO);
/* Aztec's layers, and what fits in them */
for (id layers in @[ NSNull.null, @1, @3, @4, @5, @32 ])
	for (id compact in @[ NSNull.null, @NO, @YES ])
		for (NSUInteger n = 1; n < 1900; n = n * 2 + 7) {
			NSMutableDictionary *in = [NSMutableDictionary dictionary];
			if (layers != NSNull.null)
				in[@"Layers"] = layers;
			if (compact != NSNull.null)
				in[@"CompactStyle"] = compact;
			code(@"CIAztecCodeGenerator", text(n, @"AB CD,"), in, [NSString stringWithFormat:@"%lu, layers %@, compact %@", n, layers, compact], NO);
		}
/* what raises */
for (NSArray *a in @[ @[ @"CIQRCodeGenerator", @"CorrectionLevel", @"X" ], @[ @"CIQRCodeGenerator", @"CorrectionLevel", @"LM" ], @[ @"CIAztecCodeGenerator", @"CorrectionLevel", @4 ], @[ @"CIAztecCodeGenerator", @"CorrectionLevel", @96 ], @[ @"CIAztecCodeGenerator", @"Layers", @0 ], @[ @"CIAztecCodeGenerator", @"Layers", @33 ], @[ @"CIAztecCodeGenerator", @"CompactStyle", @2 ] ])
	@try {
		code(a[0], latin(@"hello"), @{ a[1]: a[2] }, [NSString stringWithFormat:@"%@ %@", a[1], a[2]], NO);
	} @catch (NSException *e) {
		printf("%s %s: %s\n", [a[1] UTF8String], [a[2] description].UTF8String, e.reason.UTF8String);
	}
