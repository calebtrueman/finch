// SPDX-License-Identifier: MIT OR Apache-2.0
// URL loads through relays, over loopback: MASQUE relays, to a server with TLS of its own, and
// Oblivious HTTP, whose requests are opened at the end as a gateway would; what the relay is asked,
// what the app gets, and that neither is gone around when it refuses, or answers what nobody sealed.
// The same output against Apple's Foundation and Network, and Finch's (the first line names the image).
import Darwin
import Foundation
import Network
import Security

let first = TestRelay("first"), server = TestRelay("server")

final class Delegate: NSObject, URLSessionTaskDelegate {
    let accepts: Bool
    init(_ accepts: Bool) { self.accepts = accepts }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard accepts, let trust = challenge.protectionSpace.serverTrust else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

func load(_ title: String, _ configuration: ProxyConfiguration, _ url: String, method: String = "GET", body: String? = nil, trusts: Bool = true, asks: Bool = true) {
    section(title)
    first.log.reset()
    server.log.reset()
    let log = Log("client"), session = URLSessionConfiguration.ephemeral
    session.proxyConfigurations = [configuration]
    session.timeoutIntervalForRequest = 5
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = method
    request.httpBody = body.map { Data($0.utf8) }
    request.setValue("yes", forHTTPHeaderField: "X-App")
    let loader = URLSession(configuration: session, delegate: Delegate(trusts), delegateQueue: nil)
    loader.dataTask(with: request) { data, response, error in
        let response = response as? HTTPURLResponse
        log.add("got \(text(data)) \(response?.statusCode ?? 0) \(response?.value(forHTTPHeaderField: "X-Answer") ?? "") \((error as NSError?).map { "\($0.domain) \($0.code)" } ?? "")")
    }.resume()
    log.wait("got", timeout: 15)
    loader.invalidateAndCancel()
    usleep(100_000)
    /* (a request that wasn't answered may be asked again, and how often isn't said) */
    var lines: [String] = []
    for line in first.log.all where asks && !lines.contains(line) { lines.append(line) }
    first.log.reset()
    lines.forEach(first.log.add)
    dump([log, first.log] + (asks ? [server.log] : []))
}

func masque() {
    let url = "https://example.test:\(server.port)/page"
    for versions in [TestRelay.Versions.h3, .h2] {
        load("a relay over \(versions)", ProxyConfiguration(relayHops: [first.hop(versions, relayTLS(), ["X-Relay": "r"])]), url)
        load("a relay over \(versions), a server that isn't trusted", ProxyConfiguration(relayHops: [first.hop(versions)]), url, trusts: false, asks: false)
        load("a relay over \(versions) that isn't trusted", ProxyConfiguration(relayHops: [first.hop(versions, relayTLS(false))]), url, asks: false)
        first.answer(403)
        load("a relay over \(versions) that refuses", ProxyConfiguration(relayHops: [first.hop(versions)]), url, asks: false)
        first.answer(200)
    }
}

func oblivious() {
    let url = "https://example.test/a?b=c"
    func hop(_ versions: TestRelay.Versions, _ tls: NWProtocolTLS.Options = relayTLS()) -> ProxyConfiguration.RelayHop {
        let relay = NWEndpoint.url(URL(string: "https://127.0.0.1:\(first.port)")!), fields = ["X-Relay": "r"]
        return versions == .h3 ? .init(http3RelayEndpoint: relay, tlsOptions: tls, additionalHTTPHeaderFields: fields)
                               : .init(http2RelayEndpoint: relay, tlsOptions: tls, additionalHTTPHeaderFields: fields)
    }
    func through(_ hop: ProxyConfiguration.RelayHop, _ keys: Data? = nil) -> ProxyConfiguration {
        .init(obliviousHTTPRelay: hop, relayResourcePath: "/relay", gatewayKeyConfig: keys ?? first.gatewayKeys, matchDomains: ["example.test"])
    }
    load("oblivious", through(hop(.h2)), url)
    load("oblivious, a body", through(hop(.h2)), url, method: "POST", body: "what is asked")
    load("oblivious over HTTP/3, another port", through(hop(.h3)), "https://example.test:444/", method: "PUT", body: "x")
    load("oblivious, a list of keys", through(hop(.h2), Data([0, UInt8(first.gatewayKeys.count)]) + first.gatewayKeys), url)
    load("oblivious, no key at all", through(hop(.h2), Data([1, 2, 3])), url, asks: false)
    load("oblivious, another gateway's key", through(hop(.h2), server.gatewayKeys), url)
    load("oblivious, a relay that isn't trusted", through(hop(.h2, relayTLS(false))), url, asks: false)
    load("oblivious, a relay named without a URL", through(first.hop(.h2)), url, asks: false)
    for (title, how) in [("changed", 1), ("cut short", 2)] as [(String, Int32)] {
        first.spoil(how)
        load("oblivious, an answer that was \(title)", through(hop(.h2)), url)
    }
    first.spoil(0)
    for status in [403, 500, 0] as [Int32] {
        first.answer(status)
        load("oblivious, the relay answers \(status)", through(hop(.h2)), url)
    }
    first.answer(200)
}

printLoadedImage()
setvbuf(stdout, nil, _IOLBF, 0)
masque()
oblivious()
