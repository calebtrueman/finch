// SPDX-License-Identifier: MIT OR Apache-2.0
//
// The extension of finch-extension-main-test (extension-main-test.swift): its main function serves
// the connections, or with SESSIONS the sessions, that come to its process.
import ExtensionFoundation
import Foundation
import XPC

@objc protocol Answering { func answer(_ question: String, reply: @escaping (String) -> Void) }

final class Answers: NSObject, Answering {
    func answer(_ question: String, reply: @escaping (String) -> Void) { reply(made + ", " + question + "!") }
}

/// Where the framework in use is.
let image: String = {
    var info = Dl_info()
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "$s19ExtensionFoundation03AppA0Mp"),
          dladdr(symbol, &info) != 0 else { return "none" }
    return String(cString: realpath(info.dli_fname, nil) ?? strdup(info.dli_fname))
}()
/// How the extension was made, and with which framework.
nonisolated(unsafe) var made = ""

@main
struct Extension: AppExtension {
    init() { made = "made on the main thread: \(Thread.isMainThread), in \(Bundle.main.bundleURL.lastPathComponent), with \(image)" }

    #if SESSIONS
    var configuration: ConnectionHandler {
        ConnectionHandler(onSessionRequest: { request in
            request.accept { (message: [String: String]) -> [String: String]? in ["answer": made + ", " + (message["question"] ?? "") + "!"] }
        })
    }
    #else
    var configuration: ConnectionHandler {
        ConnectionHandler(onConnection: { connection in
            connection.exportedInterface = NSXPCInterface(with: Answering.self)
            connection.exportedObject = Answers()
            connection.resume()
            return true
        })
    }
    #endif
}
