# Network.framework

Date: 2026-10-17

## What this covers

Finch's Network.framework lives in `userland/Network`. Swift code provides the public
types and callbacks, and the C API (`nw_*`, CAPI*.swift, 2026-10-27) over them: each
`nw_*_t` is an object of a class conforming to its `OS_nw_*` protocol that holds the Swift
value, create and copy functions return it retained (as the headers' `NW_RETURNS_RETAINED`
says), and the headers' macros name the well-known content contexts and configuration
blocks (NetworkGlobals.m). A small Objective-C file provides DNS-SD calls. TCP and UDP traffic uses Darwin sockets. Bonjour uses Finch's
`libsystem_dnssd`, and client TLS uses Finch's Secure Transport in Security.framework.

The overlay fills the Network symbols missing from three local apps. Their missing import
counts were 99 for cmux, 156 for Gemini, and 38 for Claude Usage. After the build, each
count is zero.

## Working behavior

- Endpoints include IPv4, IPv6, names, host and port pairs, Unix socket paths, URLs, and
  Bonjour services. Bonjour service endpoints resolve through DNS-SD. URL endpoints use
  explicit ports, or the usual HTTP, HTTPS, WS, and WSS ports.
- `NWConnection` opens TCP or UDP sockets. It reports state changes, sends and receives
  data, exposes the current path, and supports callback and async send/receive calls.
  Sends and receives made before the connection is ready, or before it starts, wait for
  it, and get an error only if the connection ends first. A connection started through
  the C API lives until it's cancelled, even if the app has let go of it.
  TCP options map to socket options where Darwin provides them.
- `NWListener` accepts TCP connections. It can advertise a Bonjour service and report
  service registration changes. A finite `newConnectionLimit` counts down as connections
  arrive and pauses accepting when it reaches zero.
- `NWBrowser` browses Bonjour services. Its TXT-record mode resolves service records and
  reports TXT data. `NWPathMonitor` reads live interface addresses, reports changes, and
  also works as an async sequence.
- A UDP `NWConnectionGroup` can send and receive unicast traffic or join one multicast
  group. It can extract a peer connection and put that peer back into group handling.
- The C API covers endpoints, TXT records, parameters and protocol stacks (TCP, UDP, TLS
  and IP options and metadata), content contexts, errors (and their CFErrors), paths and
  path monitors, connections with their establishment and data-transfer reports,
  listeners, browsers and their descriptors and results, advertising, connection groups,
  and privacy, proxy and resolver configurations; `finch-network-c-test`, built with ARC,
  matches Apple's. As on Apple's, a connection refused, timed out or unreachable waits
  (with its POSIX error) for a restart rather than failing, a name that resolves to
  nothing waits with DNS's no-such-record, a final content context takes no further
  changes, and an address endpoint's hostname is its address.
- `NWParameters.ProtocolStack` (application protocols, transport, IP) and
  `NWProtocolIP` options and metadata, and TCP and UDP metadata, are present.
- `NWParameters.acceptLocalOnly` checks accepted peer addresses against the local
  interface subnets. `requiredLocalEndpoint`, local endpoint reuse, service class, and TCP
  socket options are applied to sockets.

## Limits

- Application-service discovery and its encrypted local-device connection require an
  Apple service that Finch does not provide. Those connections and browse requests fail
  with `EOPNOTSUPP`.
- TLS client connections use Finch's Secure Transport path. They honor configured version
  limits, server name, ALPN, cipher suites, session tickets, fallback and renegotiation
  settings, peer checks, client identities, and verify and challenge callbacks. TLS
  metadata reports the negotiated version and cipher, ALPN, server name, and peer
  certificates. TLS listeners, DTLS, and advanced options Finch cannot apply remain
  unavailable.
- Interface routing rules, expensive or constrained path rules, multipath, and explicit
  proxy configurations are not applied. A connection or listener that requests one of
  these unsupported rules fails with `EOPNOTSUPP`. Direct sockets do not apply system
  proxy settings.
- QUIC, WebSocket and custom framers: their options, metadata, requests, responses and
  messages (C API) hold and give back their settings, but Finch's connections don't speak
  these protocols yet, so a connection whose stack names one fails with
  `EPROTONOSUPPORT`; a framer's runtime calls only keep what they're given. Raw Ethernet
  channels report `EOPNOTSUPP` when started.
- Multicast groups with more than one member, a source filter, or unicast rejection fail
  with `EOPNOTSUPP`. One unfiltered multicast group is supported.
- Path snapshots report interfaces and IP support. They do not yet report Low Data Mode,
  gateways, or detailed reasons for an unsatisfied path. `isConstrained` is false,
  `gateways` is empty, and `supportsDNS` follows the current path status.
- Establishment reports do not include DNS or TLS timing. Data reports count application
  bytes; packet, retransmission, and timing counters that Finch cannot read are zero.

## Check

Build the framework and its comparison program, then compare the output with Apple's:

```sh
TMPDIR="$PWD/build/tmp" userland/Network/build.sh
TMPDIR="$PWD/build/tmp" make -C userland/tests ../../build/userland/finch-network-test
TMPDIR="$PWD/build/tmp" tools/host-tests.sh network-test swift-overlay-test cfnetwork-test urlsession-test
```

The Network test checks endpoint and parameter values, callback and async path monitoring,
a TCP listener and connection, a second TCP send after a complete message, a UDP echo,
and a loopback TLS handshake. Rebuilds on 2026-10-16 and 2026-10-17 passed `network-test`
and `security-test`. Repeated `urlsession-test` runs had mixed results. The failures showed
a plain HTTP dropped-download resume difference: Apple requested byte 0 while Finch
requested byte 32768. The latest combined run passed all three tests. That resume path is in
Foundation, not Network's TLS client. The four comparisons in the command above passed on
2026-10-15.

## CFNetwork class imports

On 2026-10-17, CFNetwork began re-exporting Finch's Foundation framework. Apple exposes
`NSURLSession`, `NSURLConnection` and related classes through CFNetwork's export chain;
Finch implements those classes in Foundation. The re-export lets apps that bind those names
from CFNetwork reach the same implementations without adding duplicate classes. The app
sweep now finds 44 fewer CFNetwork import pairs, and `cfnetwork-test` still matches Apple's.
