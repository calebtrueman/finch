/* What the descriptors take, keep and give back, and the codes made of them. */
#define TRY(what, ...)                                                                                          \
	do {                                                                                                    \
		@try {                                                                                          \
			__VA_ARGS__;                                                                            \
		} @catch (NSException *e) {                                                                     \
			printf("%s: %s: %s\n", what, e.name.UTF8String, e.reason.UTF8String);                   \
		}                                                                                               \
	} while (0)

static NSData *
counting(NSUInteger n)
{
	NSMutableData *d = [NSMutableData dataWithLength:n];
	for (NSUInteger i = 0; i < n; i++)
		((uint8_t *)d.mutableBytes)[i] = (uint8_t)(i * 37 + 11);
	return d;
}

/* PDF417's words: their count, then others. */
static NSData *
words(NSUInteger n)
{
	NSMutableData *d = [NSMutableData dataWithLength:n * 2];
	uint16_t *w = d.mutableBytes;
	for (NSUInteger i = 0; i < n; i++)
		w[i] = (uint16_t)(i ? i * 37 % 929 : n);
	return d;
}

static void
of_descriptor(const char *what, CIBarcodeDescriptor *d, BOOL picture)
{
	if (!d) {
		printf("%s: no descriptor\n", what);
		return;
	}
	TRY(what, {
		CIFilter *f = [CIFilter filterWithName:@"CIBarcodeGenerator"];
		[f setValue:d forKey:@"inputBarcodeDescriptor"];
		CGImageRef made = drawn(f);
		show(@(what), made, picture);
		CGImageRelease(made);
	});
}

static void
kept(const char *what, CIBarcodeDescriptor *d, CIBarcodeDescriptor *same, CIBarcodeDescriptor *other)
{
	printf("%s: equal %d %d, hashes equal %d, copy is itself %d\n", what, [d isEqual:same], [d isEqual:other], d.hash == same.hash, [d copy] == d);
	NSError *e = nil;
	NSData *a = [NSKeyedArchiver archivedDataWithRootObject:d requiringSecureCoding:YES error:&e];
	id back = a ? [NSKeyedUnarchiver unarchivedObjectOfClass:[CIBarcodeDescriptor class] fromData:a error:&e] : nil;
	printf("  read back: %s, equal %d\n", back ? NSStringFromClass([back class]).UTF8String : e.localizedDescription.UTF8String, [d isEqual:back]);
	NSDictionary *plist = a ? [NSPropertyListSerialization propertyListWithData:a options:0 format:NULL error:NULL] : nil;
	NSMutableArray *keys = [NSMutableArray array];
	for (id o in plist[@"$objects"])
		if ([o isKindOfClass:[NSDictionary class]] && !o[@"$classname"])
			for (NSString *k in o)
				if (![k isEqual:@"$class"] && ![k isEqual:@"NS.data"])
					[keys addObject:[NSString stringWithFormat:@"%@=%@", k, [o[k] isKindOfClass:[NSNumber class]] ? o[k] : @"object"]];
	printf("  coded: %s\n", [[keys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
}

static void
descriptors(void)
{
	/* which there are */
	printf("QR taken:");
	const struct { int bytes, version, mask, level; } qr[] = {{19, 1, 0, 'L'}, {16, 1, 0, 'M'}, {13, 1, 0, 'Q'}, {9, 1, 0, 'H'}, {18, 1, 0, 'L'}, {20, 1, 0, 'L'}, {0, 1, 0, 'L'}, {19, 0, 0, 'L'}, {19, 41, 0, 'L'}, {19, 1, 7, 'L'}, {19, 1, 8, 'L'}, {19, 1, 0, 'X'}, {19, 1, 0, 0}, {2956, 40, 3, 'L'}};
	for (size_t i = 0; i < sizeof qr / sizeof *qr; i++)
		TRY("QR", printf(" %d", [CIQRCodeDescriptor descriptorWithPayload:counting(qr[i].bytes) symbolVersion:qr[i].version maskPattern:(uint8_t)qr[i].mask errorCorrectionLevel:qr[i].level] != nil));
	printf("\nAztec taken:");
	const struct { int bytes, compact, layers, words; } aztec[] = {{12, 1, 1, 16}, {12, 0, 1, 16}, {12, 1, 5, 16}, {12, 1, 0, 16}, {12, 0, 33, 16}, {12, 0, 32, 16}, {12, 1, 1, 0}, {12, 1, 1, 17}, {12, 1, 1, 64}, {12, 1, 1, 65}, {12, 0, 4, 2048}, {12, 0, 4, 2049}, {0, 1, 1, 16}, {11, 1, 1, 16}, {13, 1, 1, 16}, {12, 0, 1, 1040}};
	for (size_t i = 0; i < sizeof aztec / sizeof *aztec; i++)
		TRY("Aztec", printf(" %d", [CIAztecCodeDescriptor descriptorWithPayload:counting(aztec[i].bytes) isCompact:aztec[i].compact layerCount:aztec[i].layers dataCodewordCount:aztec[i].words] != nil));
	printf("\nPDF417 taken:");
	const struct { int words, rows, columns; } pdf[] = {{4, 12, 1}, {4, 2, 6}, {4, 3, 4}, {4, 90, 1}, {4, 91, 1}, {4, 3, 30}, {4, 3, 31}, {4, 3, 0}, {0, 12, 1}, {5, 12, 1}, {13, 12, 1}, {4, 90, 30}};
	for (size_t i = 0; i < sizeof pdf / sizeof *pdf; i++)
		TRY("PDF417", printf(" %d", [CIPDF417CodeDescriptor descriptorWithPayload:words(pdf[i].words) isCompact:NO rowCount:pdf[i].rows columnCount:pdf[i].columns] != nil));
	printf("\nData Matrix taken:");
	const struct { int bytes, rows, columns, ecc; } dm[] = {{3, 10, 10, 200}, {4, 10, 10, 200}, {2, 10, 10, 200}, {0, 10, 10, 200}, {5, 8, 18, 200}, {5, 18, 8, 200}, {3, 11, 11, 200}, {3, 10, 10, 0}, {3, 9, 9, 0}, {3, 9, 9, 50}, {3, 11, 11, 140}, {3, 10, 10, 100}, {3, 10, 10, 7}, {3, 10, 12, 200}, {1558, 144, 144, 200}, {3, 0, 0, 200}};
	for (size_t i = 0; i < sizeof dm / sizeof *dm; i++)
		TRY("Data Matrix", printf(" %d", [CIDataMatrixCodeDescriptor descriptorWithPayload:counting(dm[i].bytes) rowCount:dm[i].rows columnCount:dm[i].columns eccVersion:dm[i].ecc] != nil));
	printf("\n");

	NSData *small = counting(19);
	CIQRCodeDescriptor *q = [CIQRCodeDescriptor descriptorWithPayload:small symbolVersion:1 maskPattern:5 errorCorrectionLevel:CIQRCodeErrorCorrectionLevelL];
	printf("QR: %lu bytes, version %ld, mask %d, level %c\n", q.errorCorrectedPayload.length, (long)q.symbolVersion, q.maskPattern, (char)q.errorCorrectionLevel);
	kept("QR", q, [[CIQRCodeDescriptor alloc] initWithPayload:small symbolVersion:1 maskPattern:5 errorCorrectionLevel:'L'], [CIQRCodeDescriptor descriptorWithPayload:small symbolVersion:1 maskPattern:4 errorCorrectionLevel:'L']);
	CIAztecCodeDescriptor *a = [CIAztecCodeDescriptor descriptorWithPayload:counting(6) isCompact:YES layerCount:1 dataCodewordCount:8];
	printf("Aztec: %lu bytes, compact %d, %ld layers, %ld words\n", a.errorCorrectedPayload.length, a.isCompact, (long)a.layerCount, (long)a.dataCodewordCount);
	kept("Aztec", a, [[CIAztecCodeDescriptor alloc] initWithPayload:counting(6) isCompact:YES layerCount:1 dataCodewordCount:8], [CIAztecCodeDescriptor descriptorWithPayload:counting(6) isCompact:NO layerCount:1 dataCodewordCount:8]);
	CIPDF417CodeDescriptor *p = [CIPDF417CodeDescriptor descriptorWithPayload:words(4) isCompact:NO rowCount:12 columnCount:1];
	printf("PDF417: %lu bytes, compact %d, %ld rows, %ld columns\n", p.errorCorrectedPayload.length, p.isCompact, (long)p.rowCount, (long)p.columnCount);
	kept("PDF417", p, [[CIPDF417CodeDescriptor alloc] initWithPayload:words(4) isCompact:NO rowCount:12 columnCount:1], [CIPDF417CodeDescriptor descriptorWithPayload:words(4) isCompact:YES rowCount:12 columnCount:1]);
	CIDataMatrixCodeDescriptor *m = [CIDataMatrixCodeDescriptor descriptorWithPayload:counting(3) rowCount:10 columnCount:10 eccVersion:200];
	printf("Data Matrix: %lu bytes, %ld rows, %ld columns, ecc %ld\n", m.errorCorrectedPayload.length, (long)m.rowCount, (long)m.columnCount, (long)m.eccVersion);
	kept("Data Matrix", m, [[CIDataMatrixCodeDescriptor alloc] initWithPayload:counting(3) rowCount:10 columnCount:10 eccVersion:200], [CIDataMatrixCodeDescriptor descriptorWithPayload:counting(5) rowCount:12 columnCount:12 eccVersion:200]);

	/* as codes */
	of_descriptor("QR, version 1", q, YES);
	of_descriptor("QR, version 7", [CIQRCodeDescriptor descriptorWithPayload:counting(124) symbolVersion:7 maskPattern:1 errorCorrectionLevel:'M'], NO);
	of_descriptor("Aztec, compact", a, YES);
	of_descriptor("Aztec, 1 layer", [CIAztecCodeDescriptor descriptorWithPayload:counting(6) isCompact:NO layerCount:1 dataCodewordCount:8], YES);
	for (int layers = 2; layers <= 32; layers += 5)
		of_descriptor([NSString stringWithFormat:@"Aztec, %d layers", layers].UTF8String, [CIAztecCodeDescriptor descriptorWithPayload:counting(15) isCompact:NO layerCount:layers dataCodewordCount:10], NO);
	of_descriptor("PDF417, 1 column", p, YES);
	of_descriptor("PDF417, compact", [CIPDF417CodeDescriptor descriptorWithPayload:words(4) isCompact:YES rowCount:12 columnCount:1], YES);
	of_descriptor("PDF417, level 5", [CIPDF417CodeDescriptor descriptorWithPayload:words(56) isCompact:NO rowCount:30 columnCount:4], NO);
	/* macOS keeps these but draws none */
	of_descriptor("Data Matrix, 10x10", m, NO);
	of_descriptor("Data Matrix, 8x18", [CIDataMatrixCodeDescriptor descriptorWithPayload:counting(5) rowCount:8 columnCount:18 eccVersion:200], NO);
}
