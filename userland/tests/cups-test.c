/* SPDX-License-Identifier: MIT OR Apache-2.0
 * libcups: IPP requests built, written, read back and validated; options, paper sizes, PPD
 * files, messages; and requests to a small printer of the test's own on loopback. The
 * computer's own print system is never asked (CUPS_SERVER names the test's). */
#include <arpa/inet.h>
#include <cups/cups.h>
#include <cups/ppd.h>
#include <cups/pwg.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

struct buffer { ipp_uchar_t bytes[65536]; size_t used, at; };
static ssize_t put(void *context, ipp_uchar_t *bytes, size_t count)
{
	struct buffer *b = context;
	if (b->used + count > sizeof b->bytes) return -1;
	memcpy(b->bytes + b->used, bytes, count);
	b->used += count;
	return (ssize_t)count;
}
static ssize_t take(void *context, ipp_uchar_t *bytes, size_t count)
{
	struct buffer *b = context;
	if (count > b->used - b->at) count = b->used - b->at;
	memcpy(bytes, b->bytes + b->at, count);
	b->at += count;
	return (ssize_t)count;
}

static void show(ipp_t *ipp)
{
	printf("  version %d.%d state %d length %zu\n", ippGetVersion(ipp, NULL), 0, ippGetState(ipp), ippLength(ipp));
	for (ipp_attribute_t *a = ippFirstAttribute(ipp); a; a = ippNextAttribute(ipp)) {
		char value[1024];
		ippAttributeString(a, value, sizeof value);
		printf("  %s %s (%s%s) = %s, valid %d\n", ippTagString(ippGetGroupTag(a)), ippGetName(a) ? ippGetName(a) : "-",
		    ippGetCount(a) > 1 ? "1setOf " : "", ippTagString(ippGetValueTag(a)), value, ippValidateAttribute(a));
	}
}

static ipp_t *make_media(int width, int length)
{
	ipp_t *size = ippNew(), *media = ippNew();
	ippAddInteger(size, IPP_TAG_ZERO, IPP_TAG_INTEGER, "x-dimension", width);
	ippAddInteger(size, IPP_TAG_ZERO, IPP_TAG_INTEGER, "y-dimension", length);
	ippAddCollection(media, IPP_TAG_ZERO, "media-size", size);
	ippAddString(media, IPP_TAG_ZERO, IPP_TAG_KEYWORD, "media-source", NULL, "tray-1");
	ippDelete(size);
	return media;
}

static void requests(void)
{
	puts("== requests");
	ipp_t *ipp = ippNewRequest(IPP_OP_PRINT_JOB);
	ippSetRequestId(ipp, 42);
	ippSetVersion(ipp, 2, 0);
	ippAddString(ipp, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, "ipp://localhost/printers/test");
	ippAddString(ipp, IPP_TAG_OPERATION, IPP_TAG_NAME, "job-name", NULL, "caf\303\251, \"quoted\"");
	static const char *const sides[] = { "one-sided", "two-sided-long-edge" };
	ippAddStrings(ipp, IPP_TAG_JOB, IPP_TAG_KEYWORD, "sides", 2, NULL, sides);
	ippAddBoolean(ipp, IPP_TAG_JOB, "page-delivery", 1);
	ippAddRange(ipp, IPP_TAG_JOB, "page-ranges", 1, 9);
	ippAddResolution(ipp, IPP_TAG_JOB, "printer-resolution", IPP_RES_PER_INCH, 600, 1200);
	ippAddInteger(ipp, IPP_TAG_JOB, IPP_TAG_ENUM, "orientation-requested", IPP_ORIENT_LANDSCAPE);
	ipp_t *media[] = { make_media(21000, 29700), make_media(21590, 27940) };
	ippAddCollections(ipp, IPP_TAG_JOB, "media-col", 2, (const ipp_t **)media);
	ippAddOctetString(ipp, IPP_TAG_JOB, "octets", "\1\2\3", 3);
	ippAddString(ipp, IPP_TAG_JOB, IPP_TAG_KEYWORD, "Bad Keyword", NULL, "no spaces allowed");
	show(ipp);
	/* (Apple's English has curly quotes where CUPS's own has straight ones) */
	int valid = ippValidateAttributes(ipp);
	char message[1024];
	const char *from = cupsLastErrorString();
	size_t n = 0;
	while (*from && n < sizeof message - 1) {
		bool curly = strncmp(from, "\u201c", 3) == 0 || strncmp(from, "\u201d", 3) == 0;
		message[n++] = curly ? '"' : *from;
		from += curly ? 3 : 1;
	}
	message[n] = 0;
	printf("  all valid %d: %s\n", valid, message);

	static struct buffer b;
	ippSetState(ipp, IPP_STATE_IDLE);
	printf("  written %d", ippWriteIO(&b, put, 1, NULL, ipp));
	unsigned sum = 0;
	for (size_t i = 0; i < b.used; i++) sum = sum * 31 + b.bytes[i];
	printf(", %zu bytes, sum %08x\n", b.used, sum);
	ipp_t *back = ippNew();
	printf("  read %d, id %d, operation %s\n", ippReadIO(&b, take, 1, NULL, back), ippGetRequestId(back), ippOpString(ippGetOperation(back)));
	ipp_attribute_t *a = ippFindAttribute(back, "media-col/media-size/x-dimension", IPP_TAG_INTEGER);
	printf("  nested %d\n", a ? ippGetInteger(a, 0) : -1);
	int upper, y;
	ipp_res_t units;
	printf("  range %d", ippGetRange(ippFindAttribute(back, "page-ranges", IPP_TAG_ZERO), 0, &upper));
	printf("-%d, resolution %d", upper, ippGetResolution(ippFindAttribute(back, "printer-resolution", IPP_TAG_ZERO), 0, &y, &units));
	printf("x%d %d\n", y, units);
	ippDeleteAttribute(back, ippFindAttribute(back, "sides", IPP_TAG_ZERO));
	printf("  deleted: %s\n", ippFindAttribute(back, "sides", IPP_TAG_ZERO) ? "still there" : "gone");
	for (size_t cut = 0; cut < b.used; cut += 7) {   /* cut short, it's refused */
		static struct buffer part;
		part = b;
		part.used = cut;
		part.at = 0;
		ipp_t *broken = ippNew();
		if (ippReadIO(&part, take, 1, NULL, broken) == IPP_STATE_DATA) printf("  accepted at %zu\n", cut);
		ippDelete(broken);
	}
	ippDelete(back);
	ippDelete(ipp);
	ippDelete(media[0]);
	ippDelete(media[1]);
}

static void options(void)
{
	puts("== options and paper");
	cups_option_t *o = NULL;
	int n = cupsParseOptions("sides=two-sided-long-edge media='iso_a4 210x297mm' copies=2 nofit-to-page page-ranges=1-4,7 {a=1 b=2}", 0, &o);
	for (int i = 0; i < n; i++) printf("  %s = %s\n", o[i].name, o[i].value);
	printf("  copies %s, missing %s\n", cupsGetOption("copies", n, o), cupsGetOption("nothing", n, o) ? "there" : "none");
	n = cupsRemoveOption("copies", n, &o);
	printf("  %d left\n", n);
	cupsFreeOptions(n, o);
	static const int sizes[][2] = { { 21000, 29700 }, { 21590, 27940 }, { 10160, 15240 }, { 12345, 23456 }, { 0, 0 } };
	for (int i = 0; i < 5; i++) {
		pwg_media_t *m = pwgMediaForSize(sizes[i][0], sizes[i][1]);
		printf("  %d x %d: %s, %s, %s\n", sizes[i][0], sizes[i][1], m && m->pwg ? m->pwg : "-", m && m->legacy ? m->legacy : "-", m && m->ppd ? m->ppd : "-");
	}
	static const char *const names[] = { "A4", "Letter", "Env10", "nonsense" };
	for (int i = 0; i < 4; i++) {
		pwg_media_t *m = pwgMediaForPPD(names[i]);
		printf("  %s: %s\n", names[i], m && m->pwg ? m->pwg : "-");
	}
	char text[256];
	httpEncode64_2(text, sizeof text, "user:pass", 9);
	printf("  %s", text);
	httpAssembleURIf(HTTP_URI_CODING_ALL, text, sizeof text, "ipp", NULL, "::1", 631, "/printers/%s", "a b");
	printf(" %s", text);
	char scheme[32], user[32], host[64], resource[64];
	int port, status = httpSeparateURI(HTTP_URI_CODING_ALL, "ipps://me@example.com:8631/x%20y", scheme, sizeof scheme, user, sizeof user, host, sizeof host, &port, resource, sizeof resource);
	printf(" %d %s %s %s %d %s\n", status, scheme, user, host, port, resource);
}

static void ppd(void)
{
	puts("== a PPD file");
	static const char text[] =
	    "*PPD-Adobe: \"4.3\"\n*FormatVersion: \"4.3\"\n*FileVersion: \"1.0\"\n*LanguageVersion: English\n*LanguageEncoding: ISOLatin1\n"
	    "*PCFileName: \"TEST.PPD\"\n*Manufacturer: \"Test\"\n*Product: \"(Test)\"\n*ModelName: \"Test\"\n*ShortNickName: \"Test\"\n*NickName: \"Test 1\"\n"
	    "*PSVersion: \"(3010) 0\"\n*LanguageLevel: \"3\"\n*ColorDevice: True\n*DefaultColorSpace: RGB\n*FileSystem: False\n*Throughput: \"5\"\n"
	    "*OpenUI *PageSize/Paper: PickOne\n*OrderDependency: 10 AnySetup *PageSize\n*DefaultPageSize: A4\n*PageSize A4/A4: \"a4\"\n*PageSize Letter/US Letter: \"letter\"\n*CloseUI: *PageSize\n"
	    "*OpenUI *PageRegion: PickOne\n*OrderDependency: 10 AnySetup *PageRegion\n*DefaultPageRegion: A4\n*PageRegion A4: \"a4\"\n*PageRegion Letter: \"letter\"\n*CloseUI: *PageRegion\n"
	    "*DefaultImageableArea: A4\n*ImageableArea A4: \"18 18 577 824\"\n*ImageableArea Letter: \"18 18 594 774\"\n*DefaultPaperDimension: A4\n*PaperDimension A4: \"595 842\"\n*PaperDimension Letter: \"612 792\"\n"
	    "*OpenUI *Duplex/Two-Sided: PickOne\n*OrderDependency: 20 AnySetup *Duplex\n*DefaultDuplex: None\n*Duplex None/Off: \"\"\n*Duplex DuplexNoTumble/Long Edge: \"\"\n*CloseUI: *Duplex\n"
	    "*UIConstraints: *PageSize Letter *Duplex DuplexNoTumble\n*UIConstraints: *Duplex DuplexNoTumble *PageSize Letter\n"
	    "*DefaultFont: Courier\n*Font Courier: Standard \"(1.0)\" Standard ROM\n";
	char path[] = "/tmp/finch-cups-XXXXXX";
	int fd = mkstemp(path);
	write(fd, text, sizeof text - 1);
	close(fd);
	ppd_file_t *f = ppdOpenFile(path);
	if (!f) {
		int line;
		ppd_status_t status = ppdLastError(&line);
		printf("  not opened: %s, line %d\n", ppdErrorString(status), line);
	} else {
		ppdMarkDefaults(f);
		printf("  %s, %s, color %d, %d groups, %d sizes, %d constraints, conflicts %d\n", f->manufacturer, f->nickname, f->color_device, f->num_groups, f->num_sizes, f->num_consts, ppdConflicts(f));
		printf("  marking %d", ppdMarkOption(f, "PageSize", "Letter"));
		printf(" %d, conflicts %d\n", ppdMarkOption(f, "Duplex", "DuplexNoTumble"), ppdConflicts(f));
		for (ppd_option_t *o = ppdFirstOption(f); o; o = ppdNextOption(f)) printf("  %s (%s): %s, %d choices\n", o->keyword, o->text, o->defchoice, o->num_choices);
		ppd_size_t *size = ppdPageSize(f, "A4");
		printf("  A4 %.0f x %.0f, %.0f %.0f %.0f %.0f\n", size->width, size->length, size->left, size->bottom, size->right, size->top);
		ppdClose(f);
	}
	unlink(path);
}

/* A printer that answers each request with the attributes it's known by. */
static int server;
static void *print_server(__unused void *context)
{
	http_t *http;
	while ((http = httpAcceptConnection(server, 1)) != NULL) {
		char resource[1024];
		http_state_t state;
		while ((state = httpReadRequest(http, resource, sizeof resource)) != HTTP_STATE_ERROR) {
			if (state == HTTP_STATE_WAITING) continue;
			if (state != HTTP_STATE_POST) break;
			http_status_t status;
			while ((status = httpUpdate(http)) == HTTP_STATUS_CONTINUE) ;
			ipp_t *request = ippNew(), *response;
			ipp_state_t read;
			while ((read = ippRead(http, request)) != IPP_STATE_DATA && read != IPP_STATE_ERROR) ;
			char rest[256];
			ssize_t document = 0, count;
			while (httpGetState(http) == HTTP_STATE_POST_RECV && (count = httpRead2(http, rest, sizeof rest)) > 0) document += count;
			ipp_op_t op = ippGetOperation(request);
			response = ippNewResponse(request);
			if (op == IPP_OP_CANCEL_JOB) ippSetStatusCode(response, IPP_STATUS_ERROR_NOT_FOUND);
			ippAddString(response, IPP_TAG_OPERATION, IPP_TAG_TEXT, "status-message", NULL, op == IPP_OP_CANCEL_JOB ? "No such job." : "Fine.");
			if (op == IPP_OP_PRINT_JOB) ippAddInteger(response, IPP_TAG_JOB, IPP_TAG_INTEGER, "job-id", (int)document);
			if (op == IPP_OP_GET_PRINTER_ATTRIBUTES) {
				static const char *const media[] = { "iso_a4_210x297mm", "na_letter_8.5x11in" }, *const sides[] = { "one-sided", "two-sided-long-edge" };
				ippAddStrings(response, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, "media-supported", 2, NULL, media);
				ippAddString(response, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, "media-default", NULL, media[0]);
				ippAddStrings(response, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, "sides-supported", 2, NULL, sides);
				ippAddString(response, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, "sides-default", NULL, sides[0]);
				ippAddRange(response, IPP_TAG_PRINTER, "copies-supported", 1, 99);
				ippAddInteger(response, IPP_TAG_PRINTER, IPP_TAG_INTEGER, "copies-default", 1);
				ippAddString(response, IPP_TAG_PRINTER, IPP_TAG_NAME, "printer-name", NULL, "test");
				static const char *const versions[] = { "1.1", "2.0" };
				ippAddStrings(response, IPP_TAG_PRINTER, IPP_TAG_KEYWORD, "ipp-versions-supported", 2, NULL, versions);
			}
			httpClearFields(http);
			httpSetField(http, HTTP_FIELD_CONTENT_TYPE, "application/ipp");
			httpSetLength(http, ippLength(response));
			httpWriteResponse(http, HTTP_STATUS_OK);
			ippSetState(response, IPP_STATE_IDLE);
			while ((read = ippWrite(http, response)) != IPP_STATE_DATA && read != IPP_STATE_ERROR) ;
			httpFlushWrite(http);
			ippDelete(request);
			ippDelete(response);
		}
		httpClose(http);
	}
	return NULL;
}

static void printing(void)
{
	puts("== a printer");
	struct sockaddr_in address = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
	socklen_t length = sizeof address;
	server = socket(AF_INET, SOCK_STREAM, 0);
	bind(server, (struct sockaddr *)&address, length);
	listen(server, 5);
	getsockname(server, (struct sockaddr *)&address, &length);
	pthread_t thread;
	pthread_create(&thread, NULL, print_server, NULL);

	http_t *http = httpConnect2("127.0.0.1", ntohs(address.sin_port), NULL, AF_INET, HTTP_ENCRYPTION_NEVER, 1, 5000, NULL);
	printf("  connected %d\n", http != NULL);
	if (!http) return;
	const char *uri = "ipp://127.0.0.1/ipp/print";
	ipp_t *request = ippNewRequest(IPP_OP_GET_PRINTER_ATTRIBUTES);
	ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
	ipp_t *response = cupsDoRequest(http, request, "/ipp/print");
	printf("  %s: %s\n", ippErrorString(cupsLastError()), cupsLastErrorString());
	if (response) show(response);
	ippDelete(response);

	request = ippNewRequest(IPP_OP_PRINT_JOB);
	ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
	printf("  sending %d", cupsSendRequest(http, request, "/ipp/print", CUPS_LENGTH_VARIABLE));
	char page[5000];
	memset(page, 'x', sizeof page);
	printf(" %d", cupsWriteRequestData(http, page, sizeof page));
	printf(" %d", cupsWriteRequestData(http, page, 100));
	ippDelete(request);
	response = cupsGetResponse(http, "/ipp/print");
	printf(", the printer got %d: %s\n", ippGetInteger(ippFindAttribute(response, "job-id", IPP_TAG_INTEGER), 0), cupsLastErrorString());
	ippDelete(response);

	request = ippNewRequest(IPP_OP_CANCEL_JOB);
	ippAddString(request, IPP_TAG_OPERATION, IPP_TAG_URI, "printer-uri", NULL, uri);
	ippDelete(cupsDoRequest(http, request, "/ipp/print"));
	printf("  %s: %s\n", ippErrorString(cupsLastError()), cupsLastErrorString());

	cups_option_t *o = NULL;
	int n = cupsAddOption("device-uri", uri, 0, &o);
	cups_dest_t dest = { .name = "test", .num_options = n, .options = o };
	cups_dinfo_t *info = cupsCopyDestInfo(http, &dest);
	printf("  info %d\n", info != NULL);
	if (info) {
		printf("  sides %d, long edge %d, short edge %d, copies 5 %d, 500 %d\n", cupsCheckDestSupported(http, &dest, info, CUPS_SIDES, NULL),
		    cupsCheckDestSupported(http, &dest, info, CUPS_SIDES, CUPS_SIDES_TWO_SIDED_PORTRAIT),
		    cupsCheckDestSupported(http, &dest, info, CUPS_SIDES, CUPS_SIDES_TWO_SIDED_LANDSCAPE),
		    cupsCheckDestSupported(http, &dest, info, CUPS_COPIES, "5"), cupsCheckDestSupported(http, &dest, info, CUPS_COPIES, "500"));
		ipp_attribute_t *a = cupsFindDestDefault(http, &dest, info, CUPS_MEDIA);
		printf("  default paper %s, supported %d\n", a ? ippGetString(a, 0, NULL) : "none", ippGetCount(cupsFindDestSupported(http, &dest, info, CUPS_MEDIA)));
		const char *text = cupsLocalizeDestValue(http, &dest, info, CUPS_SIDES, CUPS_SIDES_TWO_SIDED_PORTRAIT);
		printf("  in words: %s", text ? text : "none");
		text = cupsLocalizeDestOption(http, &dest, info, CUPS_MEDIA);
		printf(", %s\n", text ? text : "none");
		cups_size_t size;
		int got = cupsGetDestMediaByName(http, &dest, info, "iso_a4_210x297mm", 0, &size);
		printf("  by name %d", got);
		if (got) printf(": %s %d x %d", size.media, size.width, size.length);
		puts("");
		cupsFreeDestInfo(info);
	}
	cupsFreeOptions(n, o);
	httpClose(http);
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	setenv("CUPS_SERVER", "127.0.0.1:9", 1);   /* nobody's */
	setenv("LANG", "en_US.UTF-8", 1);
	requests();
	options();
	ppd();
	puts("== no scheduler");
	printf("  server %s, port %d, user set %d\n", cupsServer(), ippPort(), *cupsUser() != '\0');
	cupsSetUser("tester");
	printf("  %s, %s\n", cupsUser(), cupsUserAgent());
	http_t *http = httpConnect2("127.0.0.1", 9, NULL, AF_INET, HTTP_ENCRYPTION_NEVER, 1, 1000, NULL);
	printf("  connected %d: %s\n", http != NULL, cupsLastErrorString());
	printing();
	return 0;
}
