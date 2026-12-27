/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Security's QUIC engine (userland/Security/SecQUIC_Finch.h) with a client and a server in one
 * process and a network between them that loses, repeats, reorders and damages packets.
 * Finch only: the functions are Finch's own.
 *   quic-engine-test [seed]
 *   quic-engine-test storm COUNT [seed]     transfers through bad networks of every kind
 *   quic-engine-test fuzz SECONDS [seed]    damaged and made-up packets to both sides
 */
#include <Network/Network.h>
#include <Security/Security.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "../Security/SecQUIC_Finch.h"

int finch_test_make_identity(unsigned char **key, int *keyLength, unsigned char **certificate, int *certificateLength);
SecIdentityRef SecIdentityCreate(CFAllocatorRef allocator, SecCertificateRef certificate, SecKeyRef key);

/* (looked up, for the SDK's Security has none of these) */
#define EACH(X) X(CreateClient) X(PacketID) X(ServerTakes) X(CreateServer) X(Refused) X(Free) X(Receive) X(NextEvent) X(Send) X(Timeout) \
	X(TimerFired) X(GetTLS) X(Answer) X(OpenStream) X(Write) X(Written) X(Consumed) X(ResetStream) X(StopStream) \
	X(SendDatagram) X(SetKeepAlive) X(AllowStreams) X(Close) X(GetInfo)
#define DECLARE(n) static __typeof__(_FinchQUIC##n) *n;
EACH(DECLARE)

static int failures;
static void
check(bool ok, const char *what)
{
	printf("%s %s\n", ok ? "ok" : "FAIL", what);
	if (!ok)
		failures++;
}

#define STREAMS 512
typedef struct {
	FinchQUICRef q;
	bool isServer, connected, asked, closed, answers, accepts, reads;
	uint64_t how, code;
	char reason[64];
	uint64_t received[STREAMS * 4], sum[STREAMS * 4], reset[STREAMS * 4], stopped[STREAMS * 4];
	bool ended[STREAMS * 4];
	int opened, finished, datagrams;
	bool echoes, inOrder;
	int64_t lastOpened;
	uint8_t ids[32][FINCH_QUIC_MAX_CID + 1];	/* (each after its length) */
} Peer;

typedef struct Packet {
	struct Packet *next;
	double at;
	bool toServer;
	size_t length;
	uint8_t data[];
} Packet;

typedef struct { double loss, repeat, reorder, damage; } Weather;
static Packet *flying;
static Weather weather;
static double chance(void) { return drand48(); }
static double seconds(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9; }

static struct sockaddr_in clientAddress, serverAddress;
static sec_identity_t identity;
static FinchQUICSettings usual = {30000, 1 << 20, 1 << 18, 1 << 18, 1 << 18, 100, 100, 65527, 0};

static nw_protocol_options_t
make_options(sec_protocol_options_t *sec, bool isServer, bool judges)
{
	nw_protocol_options_t o = nw_tls_create_options();
	*sec = nw_tls_copy_sec_protocol_options(o);
	if (isServer)
		sec_protocol_options_set_local_identity(*sec, identity);
	if (judges)
		sec_protocol_options_set_verify_block(*sec, ^(__unused sec_protocol_metadata_t m, __unused sec_trust_t t, sec_protocol_verify_complete_t c) {
			c(true);
		}, dispatch_get_main_queue());
	return o;
}

static CFArrayRef
names(const char *name)
{
	CFStringRef s = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
	CFArrayRef a = CFArrayCreate(NULL, (const void **)&s, 1, &kCFTypeArrayCallBacks);
	CFRelease(s);
	return a;
}

static void
fly(const uint8_t *data, size_t length, bool toServer)
{
	if (chance() < weather.loss)
		return;
	int copies = chance() < weather.repeat ? 2 : 1;
	while (copies--) {
		Packet *p = malloc(sizeof(*p) + length);
		memcpy(p->data, data, length);
		p->length = length;
		p->toServer = toServer;
		p->at = seconds() + (chance() < weather.reorder ? chance() * 0.01 : 0);
		if (chance() < weather.damage)
			p->data[(size_t)(chance() * length)] ^= 1 << (int)(chance() * 8);
		Packet **at = &flying;
		while (*at && (*at)->at <= p->at)
			at = &(*at)->next;
		p->next = *at;
		*at = p;
	}
}

static uint64_t
mix(uint64_t sum, const uint8_t *data, size_t length)
{
	for (size_t i = 0; i < length; i++)
		sum = sum * 31 + data[i];
	return sum;
}

static void
hear(Peer *p)
{
	FinchQUICEvent e;
	while (NextEvent(p->q, &e)) {
		size_t s = e.stream >= 0 && e.stream < STREAMS * 4 ? (size_t)e.stream : 0;
		switch (e.type) {
		case kFinchQUICConnected: p->connected = true; break;
		case kFinchQUICVerify:
			p->asked = true;
			if (p->answers)
				Answer(p->q, p->accepts);
			break;
		case kFinchQUICStreamOpened:
			p->opened++;
			if (e.stream <= p->lastOpened && (e.stream & 2) == (p->lastOpened & 2))
				p->inOrder = false;
			p->lastOpened = e.stream;
			break;
		case kFinchQUICStreamData: {
			p->sum[s] = mix(p->sum[s], e.data, e.length);
			p->received[s] += e.length;
			if (e.flag)
				p->ended[s] = true, p->finished++;
			int64_t stream = e.stream;
			size_t length = e.length;
			if (p->echoes)
				Write(p->q, stream, e.data, length, e.flag);
			if (p->reads)
				Consumed(p->q, stream, length);
			break;
		}
		case kFinchQUICNewID:
		case kFinchQUICRetiredID: {
			bool isNew = e.type == kFinchQUICNewID;
			for (int i = 0; i < 32; i++) {
				if (isNew ? p->ids[i][0] : p->ids[i][0] != e.length || memcmp(p->ids[i] + 1, e.data, e.length))
					continue;
				p->ids[i][0] = isNew ? (uint8_t)e.length : 0;
				if (isNew)
					memcpy(p->ids[i] + 1, e.data, e.length);
				break;
			}
			break;
		}
		case kFinchQUICStreamClosed:
			if ((e.stream & 1) != p->isServer)
				AllowStreams(p->q, e.stream & 2, 1);
			break;
		case kFinchQUICStreamReset: p->reset[s] = e.code; break;
		case kFinchQUICStreamStopped: p->stopped[s] = e.code; break;
		case kFinchQUICDatagram: p->datagrams++; break;
		case kFinchQUICClosed:
			p->closed = true, p->how = e.flag, p->code = e.code;
			snprintf(p->reason, sizeof(p->reason), "%.*s", (int)e.length, (const char *)e.data);
			break;
		}
	}
}

static uint8_t packet[65536];

static void
speak(Peer *p)
{
	size_t n;
	hear(p);
	while ((n = Send(p->q, packet, sizeof(packet), NULL, NULL)))
		fly(packet, n, !p->isServer);
	hear(p);
}

static Peer client, server;
static sec_protocol_options_t serverOptions;
static CFArrayRef serverNames;
static FinchQUICSettings serverSettings;
static bool retries;
static int retriesSent;

/* Connections that late or repeated first packets began, such as a client's first try when it went
 * on to another after a Retry. The first to get anywhere is the server. */
static Peer others[8];

static Peer *
owner(const uint8_t *id, size_t length)
{
	for (int i = -1; length && i < 8; i++) {
		Peer *p = i < 0 ? &server : &others[i];
		for (int j = 0; p->q && j < 32; j++)
			if (p->ids[j][0] == length && !memcmp(p->ids[j] + 1, id, length))
				return p;
	}
	return NULL;
}

static void
arrive(Packet *p)
{
	if (!p->toServer)
		return Receive(client.q, p->data, p->length, NULL, NULL);
	uint8_t id[FINCH_QUIC_MAX_CID], reply[1500];
	size_t length = 0;
	if (!PacketID(p->data, p->length, id, &length))
		return;
	Peer *to = owner(id, length);
	if (to)
		return Receive(to->q, p->data, p->length, NULL, NULL);
	length = 0;
	int takes = ServerTakes(p->data, p->length, (struct sockaddr *)&clientAddress, retries, reply, sizeof(reply), &length);
	if (length)
		retriesSent++, fly(reply, length, false);
	Peer *room = server.q ? NULL : &server;
	for (int i = 0; !room && i < 8; i++)
		if (!others[i].q)
			room = &others[i];
	if (!takes || !room)
		return;
	OSStatus status;
	FinchQUICRef q = CreateServer(serverOptions, serverNames, &serverSettings, (struct sockaddr *)&serverAddress,
	    (struct sockaddr *)&clientAddress, p->data, p->length, &status);
	if (!q)
		return;
	Receive(q, p->data, p->length, NULL, NULL);
	int refused = Refused(q);
	if (!refused) {
		*room = (Peer){.q = q, .isServer = true, .answers = server.answers, .accepts = server.accepts, .reads = server.reads,
		    .echoes = server.echoes, .inOrder = true, .lastOpened = -1};
		return hear(room);
	}
	Free(q);
	if (refused == 2) {
		ServerTakes(p->data, p->length, (struct sockaddr *)&clientAddress, true, reply, sizeof(reply), &length);
		if (length)
			retriesSent++, fly(reply, length, false);
	}
}

static void
turn(void)
{
	double t = seconds();
	while (flying && flying->at <= t) {
		Packet *p = flying;
		flying = p->next;
		arrive(p);
		free(p);
	}
	for (int i = 0; i < 10; i++) {
		Peer *p = i == 0 ? &client : i == 1 ? &server : &others[i - 2];
		if (!p->q)
			continue;
		if (Timeout(p->q) == 0)
			TimerFired(p->q);
		speak(p);
		if (i > 1 && p->connected && !server.connected) {
			Peer was = server;
			server = *p;
			*p = was;
		}
	}
	if (!flying || flying->at > seconds())
		usleep(200);
}

static bool
until(double limit, bool (^done)(void))
{
	double end = seconds() + limit;
	while (!done()) {
		if (seconds() > end)
			return false;
		turn();
	}
	return true;
}

static void
finish(void)
{
	Free(client.q);
	Free(server.q);
	for (int i = 0; i < 8; i++)
		Free(others[i].q);
	memset(others, 0, sizeof(others));
	while (flying) {
		Packet *p = flying;
		flying = p->next;
		free(p);
	}
	memset(&client, 0, sizeof(client));
	memset(&server, 0, sizeof(server));
}

static void
begin(const char *clientName, const char *serverName, bool judges, bool serverJudges)
{
	static sec_protocol_options_t clientOptions;
	static nw_protocol_options_t keep[2];
	OSStatus status = 0;
	keep[0] = make_options(&clientOptions, false, judges);
	keep[1] = make_options(&serverOptions, true, serverJudges);
	if (serverJudges) {
		sec_protocol_options_set_peer_authentication_required(serverOptions, true);
		sec_protocol_options_set_local_identity(clientOptions, identity);
	}
	(void)keep;
	serverNames = names(serverName);
	memset(&client, 0, sizeof(client));
	memset(&server, 0, sizeof(server));
	server.isServer = true;
	client.answers = client.accepts = server.answers = server.accepts = true;
	server.echoes = true;
	client.reads = server.reads = client.inOrder = server.inOrder = true;
	client.lastOpened = server.lastOpened = -1;
	retriesSent = 0;
	client.q = CreateClient(clientOptions, "127.0.0.1", names(clientName), &usual, (struct sockaddr *)&clientAddress,
	    (struct sockaddr *)&serverAddress, &status);
	if (!client.q)
		printf("FAIL no client: %d\n", (int)status), exit(1);
}

static void
move_data(const char *what, int streams, size_t each)
{
	uint8_t *data = malloc(each);
	arc4random_buf(data, each);
	uint64_t sum = mix(0, data, each);
	__block int opened = 0;
	bool all = until(60, ^bool {
		while (client.connected && opened < streams) {
			int64_t s = OpenStream(client.q, false);
			if (s < 0)
				break;
			Write(client.q, s, data, each, true);
			opened++;
		}
		return client.finished == streams || client.closed || server.closed;
	});
	bool right = all && !client.closed && !server.closed;
	for (int i = 0; right && i < streams; i++)
		right = client.received[i * 4] == each && client.sum[i * 4] == sum && server.received[i * 4] == each;
	if (!right)
		printf("  opened %d finished %d/%d closed %d/%d how %llu code %llu, %llu %llu\n", opened, client.finished, server.finished, client.closed,
		    server.closed, client.how, client.code, server.how, server.code);
	check(right && server.inOrder && server.opened == streams, what);
	free(data);
}

static void
transfer(const char *what, int streams, size_t each)
{
	begin("test", "test", true, false);
	move_data(what, streams, each);
	finish();
}

static void
fuzz(double limit)
{
	double end = seconds() + limit;
	uint64_t rounds = 0, connections = 0;
	while (seconds() < end) {
		usual.maxDatagramFrame = 1200;
		serverSettings = usual;
		retries = chance() < 0.2;
		begin("test", "test", true, chance() < 0.3);
		weather = (Weather){0, 0.1, 0.1, chance() < 0.5 ? 0 : chance() * 0.5};
		connections++;
		int turns = (int)(chance() * 200);
		for (int i = 0; i < turns; i++) {
			turn();
			rounds++;
			if (client.connected && chance() < 0.3) {
				int64_t s = OpenStream(client.q, chance() < 0.3);
				if (s >= 0)
					Write(client.q, s, packet, (size_t)(chance() * 5000), chance() < 0.5);
				if (chance() < 0.2)
					ResetStream(client.q, s, 1);
				if (chance() < 0.2)
					StopStream(client.q, s, 2);
				SendDatagram(client.q, packet, (size_t)(chance() * 1200));
			}
			/* a real packet's start, then noise; noise alone; a cut packet */
			uint8_t junk[1500];
			size_t n = (size_t)(chance() * sizeof(junk));
			arc4random_buf(junk, sizeof(junk));
			if (flying && chance() < 0.7) {
				size_t keep = (size_t)(chance() * (double)(flying->length < n ? flying->length : n));
				memcpy(junk, flying->data, keep);
			} else if (n > 6) {
				static const uint8_t version[] = {0, 0, 0, 1};
				if (chance() < 0.5)
					memcpy(junk + 1, version, 4), junk[5] = (uint8_t)(chance() * 21);
			}
			if (n && chance() < 0.5 && server.q)
				Receive(server.q, junk, n, NULL, NULL);
			else if (n && chance() < 0.5)
				Receive(client.q, junk, n, NULL, NULL);
			else if (n) {
				uint8_t reply[1500], id[FINCH_QUIC_MAX_CID];
				size_t length;
				PacketID(junk, n, id, &length);
				if (ServerTakes(junk, n, (struct sockaddr *)&clientAddress, chance() < 0.5, reply, sizeof(reply), &length)) {
					OSStatus status;
					FinchQUICRef q = CreateServer(serverOptions, serverNames, &serverSettings, (struct sockaddr *)&serverAddress,
					    (struct sockaddr *)&clientAddress, junk, n, &status);
					if (q) {
						Receive(q, junk, n, NULL, NULL);
						Free(q);
					}
				}
			}
		}
		finish();
	}
	printf("fuzzed %llu connections, %llu rounds\n", connections, rounds);
}

int
main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
#define FIND(n) if (!(n = dlsym(RTLD_DEFAULT, "_FinchQUIC" #n))) return printf("no _FinchQUIC" #n ": not Finch's Security\n"), 1;
	EACH(FIND)
	bool fuzzes = argc > 2 && !strcmp(argv[1], "fuzz"), storms = argc > 2 && !strcmp(argv[1], "storm");
	int seedAt = fuzzes || storms ? 3 : 1;
	long seed = argc > seedAt ? atol(argv[seedAt]) : 42;
	srand48(seed);
	unsigned char *key, *certificate;
	int keyLength, certificateLength;
	if (finch_test_make_identity(&key, &keyLength, &certificate, &certificateLength))
		return 1;
	const void *k[] = {kSecAttrKeyType, kSecAttrKeyClass}, *v[] = {kSecAttrKeyTypeRSA, kSecAttrKeyClassPrivate};
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	SecKeyRef secKey = SecKeyCreateWithData(CFDataCreate(NULL, key, keyLength), attributes, NULL);
	SecCertificateRef secCertificate = SecCertificateCreateWithData(NULL, CFDataCreate(NULL, certificate, certificateLength));
	identity = sec_identity_create(SecIdentityCreate(NULL, secCertificate, secKey));
	clientAddress = (struct sockaddr_in){.sin_len = 16, .sin_family = AF_INET, .sin_port = htons(4000), .sin_addr = {htonl(0x7f000001)}};
	serverAddress = clientAddress;
	serverAddress.sin_port = htons(4433);
	serverSettings = usual;
	if (fuzzes) {
		fuzz(atof(argv[2]));
		return 0;
	}
	for (int i = 0; storms && i < atoi(argv[2]); i++) {
		weather = (Weather){chance() * 0.25, chance() * 0.3, chance() * 0.5, chance() < 0.5 ? 0 : chance() * 0.15};
		char what[96];
		snprintf(what, sizeof(what), "%d: lost %.2f repeated %.2f reordered %.2f damaged %.2f", i, weather.loss, weather.repeat,
		    weather.reorder, weather.damage);
		retries = chance() < 0.3;
		transfer(what, 1 + (int)(chance() * 30), (size_t)(chance() * 50000) + 1);
	}
	if (storms)
		return failures != 0;

	transfer("one stream there and back", 1, 100000);
	transfer("a megabyte, past every window", 1, 3 << 20);
	transfer("400 streams, 100 at a time", 400, 3000);
	weather = (Weather){0.05, 0, 0, 0};
	transfer("5% lost", 20, 50000);
	weather = (Weather){0.2, 0.1, 0.3, 0};
	transfer("20% lost, repeats, out of order", 20, 20000);
	weather = (Weather){0, 0, 0, 0.1};
	transfer("10% damaged", 20, 50000);
	weather = (Weather){0};

	retries = true;
	begin("test", "test", true, false);
	move_data("after a retry", 1, 1000);
	check(retriesSent >= 1, "the retry was sent");
	finish();
	retries = false;

	/* certificates */
	begin("test", "test", true, false);
	client.answers = false;
	until(0.5, ^bool { return false; });
	check(client.asked && !client.connected && !server.connected && server.opened == 0, "the server hears nothing until its certificate is judged");
	Answer(client.q, true);
	check(until(5, ^bool { return client.connected && server.connected; }), "and goes on when it's accepted");
	finish();
	begin("test", "test", true, false);
	client.accepts = false;
	check(until(5, ^bool { return client.closed && server.closed; }) && !server.connected && !client.connected, "refused");
	check(client.how == kFinchQUICCloseTLS && server.how == kFinchQUICCloseTransport && server.code == 0x100 + 42, "with bad_certificate");
	finish();
	begin("test", "test", false, false);
	check(until(5, ^bool { return client.closed && server.closed; }) && !server.connected && client.how == kFinchQUICCloseTLS, "self-signed: refused by SecTrust");
	finish();
	begin("test", "test", true, true);
	move_data("a client's certificate accepted", 1, 1000);
	check(server.asked, "after the server asked");
	finish();
	begin("test", "test", true, true);
	server.accepts = false;
	check(until(5, ^bool {
		if (client.connected && !client.finished && client.opened++ == 0)
			Write(client.q, OpenStream(client.q, false), "hello", 5, true);
		return client.closed && server.closed;
	}), "a client's certificate refused");
	check(!server.connected && server.opened == 0 && server.received[0] == 0, "and the server's app hears none of its data");
	finish();

	begin("one", "two", true, false);
	check(until(5, ^bool { return client.closed && server.closed; }) && client.how == kFinchQUICCloseTransport && client.code == 0x100 + 120, "no protocol in common");
	finish();

	/* streams' ends */
	begin("test", "test", true, false);
	server.echoes = false;
	until(5, ^bool { return client.connected && server.connected; });
	int64_t a = OpenStream(client.q, false), b = OpenStream(client.q, false), c = OpenStream(client.q, true);
	check(a == 0 && b == 4 && c == 2, "stream numbers");
	Write(client.q, b, "x", 1, false);
	until(5, ^bool { return server.received[4] == 1; });
	check(server.opened == 2, "a stream opens those before it");
	ResetStream(client.q, b, 7);
	StopStream(client.q, b, 8);
	Write(client.q, c, "yz", 2, true);
	until(5, ^bool { return server.reset[4] && server.stopped[4] && server.ended[2]; });
	check(server.reset[4] == 7 && server.stopped[4] == 8 && server.received[2] == 2, "reset, stop and one-way");
	check(!SendDatagram(client.q, "x", 1), "no datagrams unless both take them");
	Close(server.q, true, 77, "done");
	until(5, ^bool { return client.closed; });
	check(client.how == kFinchQUICCloseApplication && client.code == 77 && !strcmp(client.reason, "done"), "the app's error and reason");
	finish();

	/* flow control */
	begin("test", "test", true, false);
	server.echoes = server.reads = false;
	until(5, ^bool { return client.connected && server.connected; });
	a = OpenStream(client.q, false);
	uint8_t *much = calloc(1, 1 << 20);
	Write(client.q, a, much, 1 << 20, true);
	until(1, ^bool { return false; });
	check(server.received[0] == usual.maxStreamDataBidiRemote && Written(client.q, a) == server.received[0], "a peer that doesn't read isn't sent more");
	server.reads = true;
	Consumed(server.q, a, server.received[0]);
	check(until(10, ^bool { return server.ended[0]; }) && server.received[0] == 1 << 20, "until it does");
	free(much);
	finish();

	/* datagrams */
	usual.maxDatagramFrame = serverSettings.maxDatagramFrame = 1200;
	begin("test", "test", true, false);
	until(5, ^bool { return client.connected && server.connected; });
	FinchQUICInfo info;
	GetInfo(client.q, &info);
	printf("usable datagram %llu\n", info.usableDatagram);
	static uint8_t big[2000];
	check(SendDatagram(client.q, big, info.usableDatagram) && !SendDatagram(client.q, big, info.usableDatagram + 1), "datagrams up to that long");
	SendDatagram(client.q, "", 0);
	check(until(5, ^bool { return server.datagrams == 2; }), "come");
	finish();
	usual.maxDatagramFrame = serverSettings.maxDatagramFrame = 0;

	/* idle */
	usual.idleTimeout = 300;
	begin("test", "test", true, false);
	until(5, ^bool { return client.connected && server.connected; });
	double start = seconds();
	until(5, ^bool { return client.closed && server.closed; });
	double took = seconds() - start;
	check(client.how == kFinchQUICCloseIdle && server.how == kFinchQUICCloseIdle && took > 0.25 && took < 1, "both end when idle for the shorter timeout");
	finish();
	begin("test", "test", true, false);
	until(5, ^bool { return client.connected && server.connected; });
	SetKeepAlive(client.q, 100);
	until(1, ^bool { return client.closed || server.closed; });
	check(!client.closed && !server.closed, "but not when kept alive");
	/* a server that has forgotten the connection */
	Free(server.q);
	server.q = NULL;
	server.connected = false;
	OpenStream(client.q, false);
	Write(client.q, 0, big, 1000, true);
	until(5, ^bool { return client.closed; });
	check(client.how == kFinchQUICCloseReset, "a forgotten connection is reset");
	finish();
	printf("%s\n", failures ? "FAILED" : "all good");
	return failures != 0;
}
