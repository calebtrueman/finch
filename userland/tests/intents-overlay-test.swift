// SPDX-License-Identifier: MIT OR Apache-2.0
// Intents' Swift overlay: shortcuts, resolution results of optional values, the focus status,
// and strings to be localized later.
import Foundation
import Intents

func shortcuts() {
    let activity = NSUserActivity(activityType: "org.finch.test.activity")
    activity.title = "Do it"
    let first = INShortcut(userActivity: activity)
    print("activity", first.userActivity === activity, first.intent as Any)
    print(
        "equal", first == INShortcut(userActivity: activity), first.hashValue == INShortcut(userActivity: activity).hashValue,
        first == INShortcut(userActivity: NSUserActivity(activityType: "org.finch.test.other")))
    let reference = first as INShortcutReference
    print("bridged", reference.userActivity === activity, reference as INShortcut == first)
    let boxed: Any = reference
    print("cast", (boxed as? INShortcut)?.userActivity === activity, first.description == reference.description, Set([first, first]).count)
    print("answering", INShortcut(intent: INAnswerCallIntent(audioRoute: .speakerphoneAudioRoute, callIdentifier: "one")) == nil)
    let person = INPerson(
        personHandle: INPersonHandle(value: "1", type: .phoneNumber), nameComponents: nil, displayName: "A", image: nil, contactIdentifier: nil,
        customIdentifier: nil)
    let intent = INSendMessageIntent(
        recipients: [person], outgoingMessageType: .outgoingMessageText, content: "hello", speakableGroupName: nil, conversationIdentifier: "c",
        serviceName: "s", sender: nil, attachments: nil)
    let shortcut = INShortcut(intent: intent)!
    print("intent", "\(type(of: shortcut.intent!))", shortcut.userActivity as Any, (shortcut as INShortcutReference).intent != nil)
    if case .intent(let held) = shortcut { print((held as? INSendMessageIntent)?.content as Any) }
    print(shortcut == first, shortcut == INShortcut(intent: intent)!)
}

func results() {
    func name(_ result: INIntentResolutionResult) -> String { "\(type(of: result))" }
    print(name(INBooleanResolutionResult.confirmationRequired(with: true)), name(INBooleanResolutionResult.confirmationRequired(with: nil)))
    print(name(INIntegerResolutionResult.confirmationRequired(with: 3)), name(INDoubleResolutionResult.confirmationRequired(with: 1.5)))
    print(
        "focus", INFocusStatus(isFocused: true).isFocused as Any, INFocusStatus(isFocused: false).isFocused as Any, INFocusStatus().isFocused as Any)
    let intent: any INIntentSetImageKeyPath = INAnswerCallIntent()
    print(type(of: intent))
}

func strings() {
    print(NSString.deferredLocalizedIntentsString(with: "%@ of %d", "one" as NSString, 2))
    print(NSString.deferredLocalizedIntentsString(with: "%.1f", table: "Other", 2.5))
    withVaList([7]) { print(NSString.deferredLocalizedIntentsString(with: "%ld", table: "Other", arguments: $0)) }
}

@main struct IntentsOverlayTest {
    static func main() {
        var image = Dl_info()
        dladdr(unsafeBitCast(INShortcut.self as Any.Type, to: UnsafeRawPointer.self), &image)
        print("image", String(cString: image.dli_fname))
        shortcuts()
        results()
        strings()
    }
}
