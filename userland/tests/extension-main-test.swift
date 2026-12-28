// SPDX-License-Identifier: MIT OR Apache-2.0
//
// AppExtension.main(), run in a process that launchd started for a connection, as an extension's is:
// the test is an app (FinchExtensionTest.app) whose bundled XPC services become the extensions
// (extension-main-launcher.c, extension-main-service.swift). It connects to each and prints what
// they answer. Finch-only: Apple's main also wants to have been started by its extension daemon.
import Foundation
import XPC

@objc protocol Answering { func answer(_ question: String, reply: @escaping (String) -> Void) }

setvbuf(stdout, nil, _IOLBF, 0)
// the framework both are to use
var info = Dl_info()
let framework = dlopen("/System/Library/Frameworks/ExtensionFoundation.framework/ExtensionFoundation", RTLD_NOW)
dladdr(dlsym(framework, "$s19ExtensionFoundation03AppA0Mp"), &info)
let image = String(cString: realpath(info.dli_fname, nil) ?? strdup(info.dli_fname))
func say(_ kind: String, _ answer: String) { print("\(kind):", answer.replacingOccurrences(of: "with \(image),", with: "with the test's framework,")) }

// for the extensions, which launchd starts with an environment of its own
// (and a directory of its own)
let environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("DYLD_") }.map { name, paths in
    let paths = paths.split(separator: ":").map { $0.hasPrefix("/") ? String($0) : FileManager.default.currentDirectoryPath + "/" + $0 }
    return "\(name)=\(paths.joined(separator: ":"))\n"
}.joined()
let file = Bundle.main.bundlePath + ".environment"
if !environment.isEmpty { try environment.write(toFile: file, atomically: true, encoding: .utf8) }
defer { try? FileManager.default.removeItem(atPath: file) }

let connection = NSXPCConnection(serviceName: "org.finch.test.extension.connections")
connection.remoteObjectInterface = NSXPCInterface(with: Answering.self)
connection.resume()
let done = DispatchSemaphore(value: 0)
for question in ["first", "second"] {
    let proxy = connection.remoteObjectProxyWithErrorHandler { error in
        print("connections: no answer, \((error as NSError).domain) \((error as NSError).code)")
        done.signal()
    } as! any Answering
    proxy.answer(question) {
        say("connections", $0)
        done.signal()
    }
    if done.wait(timeout: .now() + 20) == .timedOut { print("connections: nothing came") }
}
connection.invalidate()

do {
    let session = try XPCSession(xpcService: "org.finch.test.extension.sessions")
    for question in ["third", "fourth"] {
        let answer: [String: String] = try session.sendSync(["question": question])
        say("sessions", answer["answer"] ?? "nothing")
    }
    session.cancel(reason: "done")
} catch {
    print("sessions: no answer,", error)
}
