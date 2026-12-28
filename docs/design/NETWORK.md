# Network.framework

Date: 2026-12-27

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

## QUIC

`QUICSession.swift` has QUIC connections, over Security's engine ([SECURITY.md](SECURITY.md), "QUIC").
A session is one QUIC connection; its streams, and its datagrams, are flows, which the connection
engine uses as it uses sockets, so that WebSocket and framers also go over a stream. Everything of one
session happens on one queue. A client has a UDP socket of its own; all of a listener's connections
share the listener's, told apart by the connection IDs in the packets.

- An `NWConnection` with QUIC parameters has a connection with one stream. A listener's
  `newConnectionHandler` gets a connection for the client as a whole and then one for each stream.
- An `NWConnectionGroup` with an `NWMultiplexGroup`, and the groups of `newConnectionGroupHandler`, have
  many: `NWConnection(from:)` opens a stream, inbound ones come to the group's `newConnectionHandler`, and
  `send` uses a stream for each message, as Apple's. The QUIC connection closes, with the group's
  `applicationError`, once the group is cancelled and the last of its streams is.
- Streams in one or both directions, datagrams (`isDatagram`), stream and connection errors, limits,
  idle timeouts, keepalives, the `nw_quic_*` functions, and `NetworkConnection<QUIC>` with `openStream`,
  `inboundStreams` and `datagrams`.
- The peer may open another stream for each that both sides and the app have finished with.

`network-quic-test` compares all this with Apple's, then runs a second process with the system's own
frameworks as the server and as the client: on a Mac, Finch's QUIC with Apple's, both ways.

What differs from Apple's, on purpose:

- `NWConnection(from:using:)` takes any QUIC options and uses their direction and `isDatagram`; Apple's
  fails with `ENETDOWN` unless they are the group's own. Extracting before the group is ready works too.
- A group's datagrams come to its receive handler. (Apple's were not seen to arrive there.)
- Writing on a stream that only the peer writes fails that stream with `EPIPE`; Apple's ends the whole
  connection.
- `applicationError` keeps the reason the app gave, and the peer of a single connection reads its code.
  `keepAlive` reads back what was set, and `.on` keeps to the shorter idle timeout.
- A message left incomplete doesn't hold back the next with another context.
- Not done: migration to another path, resumption and 0-RTT. `preferred address` is ignored.

## DTLS and pre-shared keys

TLS options over UDP are DTLS 1.2, or 1.0 if the app asks for it; TLS versions in the options say
nothing about it, as on macOS. Each message is a record in a datagram of its own, 16,384 bytes at most
(`EMSGSIZE` beyond, `ENOTSUP` for a message in parts). A refusal is told to the other side with an alert,
over TCP too. Pre-shared keys work over TLS and DTLS as macOS's do: with a key only suites that use keys
are offered (those the app chose, or `TLS_PSK_WITH_AES_128_GCM_SHA256`), at most in TLS 1.2, with an
identity hint and a selection block. `finch-network-dtls-test` compares this with Apple's, through a relay that
loses, doubles, delays and forges packets, and then between two processes as `finch-network-quic-test` does.

What differs from Apple's:

- When the server's first flight is lost, Finch's sends it again; Apple's was not seen to recover.
  An empty datagram is ignored; it ends Apple's connection.
- Apple's client takes up an accepted session with the same address again without asking the verify
  block. Finch's asks each time.
- The handshake waits while a key's selection block decides, for a minute at most, and the connection
  can't be cancelled meanwhile. `TLS_PSK_WITH_CHACHA20_POLY1305_SHA256` is used if chosen; Apple's ignores it.
- A TLS 1.3 connection never uses a pre-shared key of the app's, on either.

A connection to a name goes through a flow, as Apple's: what comes has the context `endpoint_flow`, and
receives stay pending while the connection waits.

## A UDP listener's connections

Each connection of a UDP listener has a socket of its own, bound to the listener's port and connected to
its peer. Others' datagrams can get into it: the kernel picks a datagram's socket first and puts the
datagram in it later, by when that socket may have been connected. So such a connection looks at who sent
each datagram, and hands others' back to the listener. A new peer's datagram waits in the listener while
the process has no descriptor for its socket. Different from macOS's, where of forty peers that sent at once
a quarter or so got no answer. `finch-network-datagrams-test` (Finch only) makes both happen each time.

## A listener's port

A listener is one IPv6 socket for both families. XNU lets such a socket have a port that an IPv4 socket has
already: always, for UDP, when the kernel chooses it, and for UDP and TCP when the app names it and the other
is bound to every address. IPv4 packets then go to the other. Until 2026-12-27 Finch's listener was "ready"
there; clients timed out (`finch-network-dtls-test`, now and then), and what they sent went to another
program. The listener now takes the port on IPv4 first, as a claim, and fails with `EADDRINUSE` if it can't
(`finch-network-listener-port-test`, as Apple's). With `allowLocalEndpointReuse` that claim would succeed on
a port held on one address alone, 127.0.0.1 say, so a TCP listener asks for each of this computer's addresses.
Different on purpose: right after a connection on the port has ended, a sharing listener starts (that is what
sharing is for); Apple's fails with `EADDRINUSE` then.

## Proxies

`Proxy.swift` takes TCP connections through the proxies of `NWParameters.PrivacyContext` (and of the C
API's `nw_privacy_context_add_proxy`): HTTP CONNECT, over TLS if the configuration has options for it, and
SOCKS 5, both with a password if one is asked for. Rules follow Apple's: match and excluded domains, the
next proxy when one fails, a direct connection after the last only if `allowFailover` says so, and never a
proxy for this computer itself. The proxy looks up names; Finch doesn't. As on macOS, UDP doesn't go through
these proxies but directly, and `preferNoProxies` doesn't keep a connection from a proxy set this way.

`finch-network-proxy-test` compares this with Apple's. A proxy that asks for a password nobody gave, or
refuses one, isn't compared: macOS asks the user then, with a dialog. `finch-network-proxy-auth-test` has
those cases for Finch alone, and stops if other frameworks are loaded. Finch's connection waits with `EAUTH`.

What differs from Apple's: an IPv6 address has its brackets in the CONNECT request; an answer that isn't
HTTP is an error (Apple's hands it to the app as the server's); and what a server sends along with a SOCKS
proxy's answer is kept.

### The system's proxies

A TCP connection without proxies of its own follows the system's: the HTTPS proxy, by CONNECT, then SOCKS,
a script's or an automatic configuration's answer, and the exceptions (`_FinchProxyRoutes` in Foundation, the
same rules as URL loading). `preferNoProxies` tries the direct way first. A proxy that can't be used, or a
script that can't be fetched, fails the connection: it doesn't go around. This computer's own names and
addresses never go to a proxy. `finch-network-system-proxy-test` checks this for Finch alone, with settings that a
library of the test's gives it (`system-proxies.c`): Apple's would need this Mac's settings changed.

### Relays

`Relay.swift` takes connections through relays (MASQUE), one or a chain: TCP by CONNECT, UDP and so QUIC by
connect-udp (RFC 9298), over HTTP/3 or HTTP/2 (`RelayHTTP.m`, by nghttp3 and nghttp2, over the same QUIC and TLS
as the app's own connections). A tunnel is a `ContentTransport`, as a socket is, so the app's protocols stand on
it unchanged, and so does the connection to the next relay. A relay with both kinds of address is asked over
HTTP/3, and after a second, or at once if that fails, over HTTP/2 too.

The next configuration, or with `allowFailover` a direct connection, is tried when a relay fails; otherwise the
connection waits, with Apple's errors: `ECONNREFUSED` for an answer that isn't 2xx, `EAGAIN` for a reset, the TLS
error for a relay that isn't trusted, `ENOTCONN` (HTTP/3) or `ECONNRESET` (HTTP/2) for one that has no UDP. A
relay's own refusal isn't asked again over the other version. A UDP packet that is too long for one of the
relay's goes in a capsule on the stream (RFC 9297, 3.5).

`finch-network-relay-test` compares this with Apple's against relays of the test's own (`relay-test-server.c`),
`finch-urlsession-relay-test` URL loads through them, and `finch-network-relay-refusal-test` has what can't be
compared: a relay that asks for a password (macOS might ask the user), and chains that mix HTTP/3 and HTTP/2,
which macOS goes around, to DNS. Different on purpose: each connection has its own connection to the relay
(Apple's keeps an HTTP/3 one for the next); Finch doesn't offer to have QUIC's packets forwarded
(`proxy-quic-forwarding`), which it can't do; and a field with a name HTTP can't have fails the connection
(Apple's stops the program).

A relay that answers 407 leaves the connection waiting with `EAUTH`. If it offers Basic and the configuration
has a password, that is sent, once to each relay of the configuration that asks, on a new connection; an app's
own `Proxy-Authorization` field is left as it is.

### Oblivious HTTP

An Oblivious HTTP configuration is for URL loads (`ObliviousHTTP.swift`, RFC 9458 and 9292). Foundation gets a
socket for one HTTP/1.1 request, whose other end is Network, in the same process: that writes the request as
binary HTTP, seals it for the gateway (HPKE with X25519, HKDF-SHA256 and AES-GCM, by corecrypto), posts it to the
relay and opens the answer. Redirects, cookies and the rest are Foundation's, as for any load. As with Apple's,
the relay is named by a URL, a request ends in a random number of zeros, an answer that nobody sealed is
`NSURLErrorUserAuthenticationRequired`, and a status of the relay's own is the load's, with no body.

A connection that isn't a request (`NWConnection`, a WebSocket) can't go that way. Apple's goes directly then;
Finch's waits with `EOPNOTSUPP`, as it can't be what the app meant. Not done: other key types than X25519, and
answers in parts.

### URL loading

`URLSessionConfiguration` has `proxyConfigurations` (its Swift half is `ProxyTunnel.swift` here), and a
session follows it, its `connectionProxyDictionary` and the system's settings; until 2026-12-27 it kept
the dictionary and went past the proxy. The order is Apple's: a dictionary whose answer for the URL is a
proxy, then `proxyConfigurations`, then the system's. A configuration always makes a tunnel, for http too;
a dictionary's HTTP proxy gets http requests whole and a CONNECT for https. Neither carries HTTP/3.
Foundation's half is `NSURLSessionProxy.m`; a tunnel through a configuration is opened by Network's own
engine and handed over as a socket, so URL loading has relays as well.

Whatever can't be followed fails the load: a proxy that is not there or says no, a script that can't be
fetched or run, SOCKS 4, a relay that refuses. Only `allowFailover`, or a script or list that says DIRECT, leads past.
A 407 is answered with Basic or Digest, from the delegate, the credential storage or the configuration's
own password, and only if a proxy of the session's sent it: a server that answers 407 gets nothing.

`finch-urlsession-proxy-test` compares all this with Apple's, on the loopback;
`finch-urlsession-proxy-auth-test` has the passwords and refusals for Finch alone. Different on purpose:
the app's own `Proxy-Authorization` header goes to a proxy only (Apple's sends it to the server too), and an
answer to CONNECT that isn't HTTP is an error. Open: NTLM and Negotiate proxies, SOCKS 4, a 407 for a
WebSocket through an HTTP proxy, HTTP/3 through a proxy, and scripts that aren't constant (CFNetwork runs
those that only return a string).

## NetworkExtension

`userland/NetworkExtension` has the settings of VPNs and nothing that runs one. macOS keeps an app's
configurations in a helper (nehelper), runs them in nesessionmanager, and has the tunnel's packets
go through a provider, the app's own extension. Finch has none of these, so an app must be able to
tell that there is no VPN:

- **Settings work as macOS's.** NEVPNProtocol and its IPSec, IKEv2 and tunnel provider kinds, IKEv2's
  security associations and PPK, the tunnel network settings (addresses, routes, DNS, DNS over TLS and
  HTTPS, proxies), on-demand and connection rules, and app rules. They have macOS's defaults, archive
  keys, copies, equality, descriptions and checks, and decoding refuses values of the wrong class.
- **Nothing is kept.** `loadFromPreferences`, `saveToPreferences`, `removeFromPreferences` and
  `loadAllFromPreferences` give `NEVPNErrorDomain` 5 (`configurationReadWriteFailed`), "IPC failed",
  which is macOS's answer when its helper can't be reached. A save checks the configuration first, and
  gives code 1 (`configurationInvalid`) with macOS's messages if something is wrong with it.
- **Nothing starts.** A connection's status is always `invalid`, that of a configuration that isn't
  saved. Starting it, or sending its provider a message, fails with code 1. No notification is posted.
- **What isn't done isn't there.** No provider class exists (NEPacketTunnelProvider, NEAppProxyProvider,
  the filter and DNS proxy providers), so an extension that is one doesn't load rather than seem to run.
  Also open: NERelayManager, NEDNSSettingsManager, NEDNSProxyManager, NEFilterManager,
  NETransparentProxyManager, NEAppProxyProviderManager, NEAppPushManager, NEHotspot*, the flows,
  the older NW* classes, and what the framework has in Swift: NEURLFilter and
  `postQuantumKeyExchangeMethods` of IKEv2's associations (Objective-C's property of numbers works).

A survey of the imports of macOS's own apps and sixteen others found one that uses the framework,
Tailscale. Its app uses the classes above; its system extension needs a packet tunnel provider.

Two things of an archive from macOS aren't kept when it is decoded: keychain items for passwords, and
IKEv2's arrays of several associations. References to keychain items are.

`networkextension-test` compares the settings with macOS's, in memory only: it never loads, saves or
starts. `networkextension-refusal-test` checks the failures above. It runs on Finch only, and stops at
once on macOS's framework, where it would change the user's VPN settings.

## Limits

- Application-service discovery and its encrypted local-device connection require an
  Apple service that Finch does not provide. Those connections and browse requests fail
  with `EOPNOTSUPP`.
- TLS client connections use Finch's Secure Transport path. They honor configured version
  limits, server name, ALPN, cipher suites, session tickets, fallback and renegotiation
  settings, peer checks, client identities, and verify and challenge callbacks. TLS
  metadata reports the negotiated version and cipher, ALPN, server name, and peer
  certificates. Finch's Secure Transport judges the server's
  certificate during the handshake, before it finishes or sends a client certificate
  (`ssl-server-auth-test`).
  A TLS failure before the connection is ready leaves it waiting, as macOS's.
- Required and prohibited interfaces, by name or type, hold for connections and listeners
  (`network-interface-test`): the socket is bound to the interface, and one that has none it may use
  waits with `ENETDOWN`. A name is still looked up over whichever interface the system's resolvers
  use. Where macOS refuses a client of a listener that isn't on its interface, Finch's hears nothing,
  or is let go at once if the interface is prohibited. Browsers and connection groups with such
  rules, and expensive or constrained path rules and multipath anywhere, fail with `EOPNOTSUPP`.
  UDP doesn't follow the system's proxy settings.
- Raw Ethernet channels report `EOPNOTSUPP` when started.
- `NetworkBrowser` and Bonjour listeners of the structured API have not been compared with
  macOS's, since that would advertise on the local network.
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
         network-tls-listener-test network-quic-test network-stress-test; do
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
