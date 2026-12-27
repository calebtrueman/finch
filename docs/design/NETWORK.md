# Network.framework

Date: 2026-12-26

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
- Protocols are layers over a non-blocking socket (`Engine.swift`): TLS, WebSocket and an
  app's framers, in any order the parameters give. Each connection works on its own serial
  queue; nothing waits on one of dispatch's shared threads.
- WebSocket (`WebSocket.swift`), as client and server: subprotocols, headers, the request
  handler, fragments, ping and pong, close codes, maximum size, automatic pongs, and
  skipping the handshake.
- Framers (`Framer.swift`): `NWProtocolFramerImplementation` and `nw_framer_*`, with
  handshakes, wake-ups, deferred stops, passing through, and messages with values.
- The structured concurrency API of macOS 26: `NetworkConnection`, `NetworkListener`,
  `NetworkBrowser` and the stacks built from `TCP`, `UDP`, `TLS`, `WebSocket`, `TLV`,
  `Coder` and `Framer`, over the same engine.
- TLS listeners, with the identity in the options.
- A connection's path comes from its endpoints: one to this machine itself goes through
  lo0 and is satisfied whatever other interfaces are up. `NWPathMonitor` without a network
  is unsatisfied, as on macOS.
- `NWListener` accepts TCP and UDP connections. It can advertise a Bonjour service and report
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
  certificates. DTLS and pre-shared keys are unavailable. In TLS 1.3 Finch's Secure Transport
  judges the server's certificate after its own Finished message, not before: a server sees
  a completed handshake from a client that then refuses it. No application data is sent.
  A TLS failure before the connection is ready leaves it waiting, as macOS's.
- Interface routing rules, expensive or constrained path rules, multipath, and explicit
  proxy configurations are not applied. A connection or listener that requests one of
  these unsupported rules fails with `EOPNOTSUPP`. Direct sockets do not apply system
  proxy settings.
- QUIC: options and metadata hold their settings, but the tree's OpenSSL is built without
  QUIC, so a connection whose stack names it fails with `EPROTONOSUPPORT`, as do opening a
  stream and `datagrams`. Raw Ethernet channels report `EOPNOTSUPP` when started.
- `NetworkBrowser` and Bonjour listeners of the structured API have not been compared with
  macOS's, since that would advertise on the local network.
- `URLSessionConfiguration.proxyConfigurations` is absent: Finch's URL loading has no
  proxy support for it, and keeping the value would silently bypass the proxy.
- Details that differ from macOS: a WebSocket frame that arrives together with the request
  is delivered (macOS's server drops it); after a failure all received messages come before
  the error (macOS's may attach it to the first); a server connection closes its socket when
  it fails, not when cancelled; an accepted connection dropped without being started is
  closed; TLV metadata always has the message's real length; a second `run` of a cancelled
  `NetworkListener` throws `ECANCELED` (macOS's doesn't return); reading an integer cut
  short by the end throws `ENODATA` (macOS's traps).
- Multicast groups with more than one member, a source filter, or unicast rejection fail
  with `EOPNOTSUPP`. One unfiltered multicast group is supported.
- Path snapshots report interfaces and IP support. They do not yet report Low Data Mode,
  link quality or detailed reasons for an unsatisfied path. `isConstrained` is false.
- Establishment reports do not include DNS or TLS timing. Data reports count application
  bytes; packet, retransmission, and timing counters that Finch cannot read are zero.

## Check

Build the framework and its comparison programs, then compare the output with Apple's. They
use only this machine's loopback interface; TLS identities are made for each run:

```sh
TMPDIR="$PWD/build/tmp" userland/Network/build.sh
for t in network-test network-c-test network-c-protocols-test network-loopback-test \
         network-websocket-test network-framer-test network-structured-test \
         network-tls-listener-test network-stress-test; do
    TMPDIR="$PWD/build/tmp" make -C userland/tests ../../build/userland/finch-$t
    TMPDIR="$PWD/build/tmp" tools/host-tests.sh $t
done
TMPDIR="$PWD/build/tmp" tools/host-tests.sh websocket-test swift-overlay-test cfnetwork-test urlsession-test
```

The Network test checks endpoint and parameter values, callback and async path monitoring,
a TCP listener and connection, a second TCP send after a complete message, a UDP echo,
and a loopback TLS handshake. `network-loopback-test` checks paths and data for 127.0.0.1,
::1 and localhost and needs no network. `network-stress-test` opens 100 connections at a
time, also with dispatch's worker threads all blocked, and checks that sockets and handlers
are let go. Rebuilds on 2026-10-16 and 2026-10-17 passed `network-test`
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
