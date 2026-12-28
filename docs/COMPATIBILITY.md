# Finch compatibility coverage

SDK baseline: macOS SDK 26.4 (arm64e).

This report compares public C declarations and SDK export lists, Objective-C classes, methods and properties, and Swift declarations from the SDK interfaces. It follows public TAPI re-exports, checks C symbols and Swift API declarations against Finch's built Swift modules where they exist, and checks Swift symbols otherwise. It asks Finch's loaded classes whether they answer the listed selectors. A library's re-exported symbols and classes (libSystem's, for one) are read from the Finch images it re-exports, on disk, since loading Finch's libSystem into the host process is not possible. These checks show API presence; they do not prove matching behavior. Public framework bundles, including nested subframeworks, and public dylib stubs under usr/lib, including its subfolders, are included. PrivateFrameworks and underscore-named framework bundles are excluded. A stub that is another name for a listed framework's library is counted once, with that framework, and what the Swift compiler itself adds to imported C types is not counted.

Behavior-verified counts come from item IDs in build/compat-results/*.json. Generated comparison records count only when the item's run matches the saved SDK, test code, and Finch image for this report, the Finch image was loaded during the run, and both sides produced output. Standalone verified IDs without item records are kept as history but are not counted. These checks cover the recorded safe inputs, not every input an API can accept. Constant checks also merge into the framework files. The full name-by-name report is kept in build/api-coverage.json.

Overall: **71.3%** (404,312 of 566,762 API items across 807 parsed frameworks or dylibs).

7 frameworks or dylibs had a parse or load issue and are left out of the overall percentage. 85 parsed successfully but had no public macOS API items.

| Framework or dylib | API items | Present | Missing | Coverage | Behavior verified | Status |
|---|---:|---:|---:|---:|---:|---|
| Accelerate | 13,547 | 13,147 | 400 | 97.0% | 0/13547 | complete |
| Accelerate/vecLib/libBNNS | 269 | 165 | 104 | 61.3% | 0/269 | complete |
| Accelerate/vecLib/libLinearAlgebra | 42 | 42 | 0 | 100.0% | 0/42 | complete |
| Accelerate/vecLib/libQuadrature | 1 | 1 | 0 | 100.0% | 0/1 | complete |
| Accelerate/vecLib/libSparse | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| Accelerate/vecLib/libSparseBLAS | 127 | 127 | 0 | 100.0% | 0/127 | complete |
| Accelerate/vecLib/libvDSP | 469 | 469 | 0 | 100.0% | 0/469 | complete |
| Accelerate/vecLib/libvMisc | 582 | 542 | 40 | 93.1% | 0/582 | complete |
| Accelerate/vImage | 591 | 591 | 0 | 100.0% | 0/591 | complete |
| Accessibility | 320 | 307 | 13 | 95.9% | 14/320 | complete |
| Accounts | 70 | 41 | 29 | 58.6% | 16/70 | complete |
| ACIPCBTLib | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ActivityKit | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| AddressBook | 975 | 0 | 975 | 0.0% | 0/975 | complete |
| AdServices | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| AdSupport | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| AppIntents | 4,043 | 4,004 | 39 | 99.0% | 0/4043 | complete |
| AppKit | 29,706 | 27,343 | 2,363 | 92.0% | 2257/29706 | complete |
| AppleConvergedTransport | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| AppleScriptKit | 96 | 0 | 96 | 0.0% | 0/96 | complete |
| AppleScriptObjC | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| ApplicationServices | 6,898 | 5,941 | 957 | 86.1% | 0/6898 | complete |
| ApplicationServices/ATS | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ApplicationServices/ATSUI | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ApplicationServices/ColorSyncLegacy | 120 | 0 | 120 | 0.0% | 0/120 | complete |
| ApplicationServices/HIServices | 198 | 102 | 96 | 51.5% | 25/198 | complete |
| ApplicationServices/PrintCore | 150 | 119 | 31 | 79.3% | 0/150 | complete |
| ApplicationServices/QD | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ApplicationServices/SpeechSynthesis | 119 | 0 | 119 | 0.0% | 0/119 | complete |
| AppTrackingTransparency | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| ARKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| AudioAccessoryKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| AudioToolbox | 367 | 192 | 175 | 52.3% | 0/367 | complete |
| AudioUnit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| AudioVideoBridging | 627 | 0 | 627 | 0.0% | 0/627 | complete |
| AuthenticationServices | 1,243 | 286 | 957 | 23.0% | 33/1243 | complete |
| AutomaticAssessmentConfiguration | 47 | 0 | 47 | 0.0% | 0/47 | complete |
| AutomaticAssessmentConfiguration/AACClient | 3 | 0 | 3 | incomplete | 0/3 | incomplete |
| AutomaticAssessmentConfiguration/AACDependencies | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| Automator | 187 | 0 | 187 | 0.0% | 0/187 | complete |
| AVFAudio | 724 | 664 | 60 | 91.7% | 84/724 | complete |
| AVFoundation | 3,232 | 2,192 | 1,040 | 67.8% | 0/3232 | complete |
| AVKit | 138 | 69 | 69 | 50.0% | 0/138 | complete |
| AVRouting | 47 | 0 | 47 | 0.0% | 0/47 | complete |
| BackgroundAssets | 1,439 | 0 | 1,439 | 0.0% | 0/1439 | complete |
| BackgroundTasks | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| BrowserEngineCore | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| BrowserEngineKit | 334 | 0 | 334 | 0.0% | 0/334 | complete |
| BusinessChat | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| CalendarStore | 129 | 0 | 129 | 0.0% | 0/129 | complete |
| CallKit | 101 | 0 | 101 | 0.0% | 0/101 | complete |
| Carbon | 7,367 | 6,145 | 1,222 | 83.4% | 0/7367 | complete |
| Carbon/CommonPanels | 43 | 0 | 43 | 0.0% | 0/43 | complete |
| Carbon/Help | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| Carbon/HIToolbox | 261 | 135 | 126 | 51.7% | 44/261 | complete |
| Carbon/ImageCapture | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| Carbon/Ink | 22 | 0 | 22 | 0.0% | 0/22 | complete |
| Carbon/OpenScripting | 69 | 69 | 0 | 100.0% | 0/69 | complete |
| Carbon/SecurityHI | 26 | 0 | 26 | 0.0% | 0/26 | complete |
| Carbon/SpeechRecognition | 42 | 0 | 42 | 0.0% | 0/42 | complete |
| CarKey | 102 | 0 | 102 | 0.0% | 0/102 | complete |
| CFNetwork | 268 | 258 | 10 | 96.3% | 132/268 | complete |
| Charts | 840 | 0 | 840 | 0.0% | 0/840 | complete |
| Cinematic | 279 | 0 | 279 | 0.0% | 0/279 | complete |
| ClassKit | 188 | 0 | 188 | 0.0% | 0/188 | complete |
| ClassKitUI | 20 | 0 | 20 | 0.0% | 0/20 | complete |
| CloudKit | 1,254 | 900 | 354 | 71.8% | 0/1254 | complete |
| Cocoa | 30,732 | 27,962 | 2,770 | 91.0% | 0/30732 | complete |
| Collaboration | 48 | 0 | 48 | 0.0% | 0/48 | complete |
| ColorSync | 205 | 205 | 0 | 100.0% | 150/205 | complete |
| Combine | 1,299 | 1,292 | 7 | 99.5% | 0/1299 | complete |
| CompositorServices | 114 | 0 | 114 | 0.0% | 0/114 | complete |
| Contacts | 828 | 557 | 271 | 67.3% | 309/828 | complete |
| ContactsUI | 62 | 8 | 54 | incomplete | 0/62 | incomplete |
| CoreAudio | 67 | 67 | 0 | 100.0% | 0/67 | complete |
| CoreAudioKit | 54 | 0 | 54 | 0.0% | 0/54 | complete |
| CoreAudioTypes | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| CoreBluetooth | 225 | 111 | 114 | 49.3% | 0/225 | complete |
| CoreData | 1,026 | 759 | 267 | 74.0% | 96/1026 | complete |
| CoreDisplay | 495 | 0 | 495 | 0.0% | 0/495 | complete |
| CoreFoundation | 1,614 | 1,614 | 0 | 100.0% | 371/1614 | complete |
| CoreGraphics | 1,176 | 1,176 | 0 | 100.0% | 130/1176 | complete |
| CoreHaptics | 128 | 90 | 38 | 70.3% | 0/128 | complete |
| CoreHID | 3,214 | 0 | 3,214 | 0.0% | 0/3214 | complete |
| CoreImage | 1,900 | 1,674 | 226 | 88.1% | 269/1900 | complete |
| CoreLocation | 309 | 198 | 111 | 64.1% | 3/309 | complete |
| CoreMedia | 739 | 718 | 21 | 97.2% | 372/739 | complete |
| CoreMediaIO | 168 | 167 | 1 | 99.4% | 0/168 | complete |
| CoreMIDI | 319 | 116 | 203 | 36.4% | 67/319 | complete |
| CoreMIDIServer | 319 | 0 | 319 | 0.0% | 0/319 | complete |
| CoreML | 914 | 541 | 373 | 59.2% | 0/914 | complete |
| CoreMotion | 232 | 0 | 232 | 0.0% | 0/232 | complete |
| CoreServices | 3,740 | 3,253 | 487 | 87.0% | 0/3740 | complete |
| CoreServices/AE | 136 | 107 | 29 | 78.7% | 4/136 | complete |
| CoreServices/CarbonCore | 847 | 676 | 171 | 79.8% | 11/847 | complete |
| CoreServices/DictionaryServices | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| CoreServices/FSEvents | 22 | 22 | 0 | 100.0% | 0/22 | complete |
| CoreServices/LaunchServices | 295 | 230 | 65 | 78.0% | 163/295 | complete |
| CoreServices/Metadata | 269 | 219 | 50 | 81.4% | 211/269 | complete |
| CoreServices/OSServices | 166 | 90 | 76 | 54.2% | 33/166 | complete |
| CoreServices/SearchKit | 79 | 0 | 79 | 0.0% | 0/79 | complete |
| CoreServices/SharedFileList | 42 | 37 | 5 | 88.1% | 15/42 | complete |
| CoreSpotlight | 447 | 336 | 111 | 75.2% | 15/447 | complete |
| CoreTelephony | 264 | 0 | 264 | 0.0% | 0/264 | complete |
| CoreText | 382 | 382 | 0 | 100.0% | 127/382 | complete |
| CoreTransferable | 93 | 93 | 0 | 100.0% | 1/93 | complete |
| CoreVideo | 548 | 548 | 0 | 100.0% | 174/548 | complete |
| CoreWLAN | 174 | 104 | 70 | 59.8% | 11/174 | complete |
| CreateML | 1,798 | 0 | 1,798 | 0.0% | 0/1798 | complete |
| CreateMLComponents | 2,258 | 0 | 2,258 | 0.0% | 0/2258 | complete |
| CryptoKit | 727 | 673 | 54 | 92.6% | 0/727 | complete |
| CryptoTokenKit | 222 | 117 | 105 | 52.7% | 0/222 | complete |
| DataDetection | 123 | 123 | 0 | 100.0% | 0/123 | complete |
| DeclaredAgeRange | 50 | 0 | 50 | 0.0% | 0/50 | complete |
| DeveloperToolsSupport | 56 | 56 | 0 | 100.0% | 0/56 | complete |
| DeviceActivity | 10 | 0 | 10 | 0.0% | 0/10 | complete |
| DeviceCheck | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| DeviceDiscoveryExtension | 46 | 0 | 46 | 0.0% | 0/46 | complete |
| DirectoryService | 96 | 0 | 96 | 0.0% | 0/96 | complete |
| DiscRecording | 1,267 | 0 | 1,267 | 0.0% | 0/1267 | complete |
| DiscRecordingUI | 81 | 0 | 81 | 0.0% | 0/81 | complete |
| DiskArbitration | 85 | 85 | 0 | 100.0% | 46/85 | complete |
| DockKit | 217 | 0 | 217 | 0.0% | 0/217 | complete |
| DriverKit | 161 | 0 | 161 | 0.0% | 0/161 | complete |
| DVDPlayback | 114 | 0 | 114 | 0.0% | 0/114 | complete |
| EventKit | 347 | 0 | 347 | 0.0% | 0/347 | complete |
| ExceptionHandling | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| ExecutionPolicy | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| ExtensionFoundation | 111 | 56 | 55 | 50.5% | 0/111 | complete |
| ExtensionKit | 151 | 0 | 151 | 0.0% | 0/151 | complete |
| ExternalAccessory | 48 | 0 | 48 | 0.0% | 0/48 | complete |
| FamilyControls | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| FileProvider | 391 | 0 | 391 | 0.0% | 0/391 | complete |
| FileProviderUI | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| FinanceKit | 45 | 0 | 45 | 0.0% | 0/45 | complete |
| FinanceKitUI | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| FinderSync | 25 | 0 | 25 | 0.0% | 0/25 | complete |
| ForceFeedback | 20 | 20 | 0 | 100.0% | 0/20 | complete |
| Foundation | 13,974 | 13,862 | 112 | 99.2% | 946/13974 | complete |
| FoundationModels | 442 | 0 | 442 | 0.0% | 0/442 | complete |
| FSKit | 312 | 0 | 312 | 0.0% | 0/312 | complete |
| GameController | 974 | 554 | 420 | 56.9% | 0/974 | complete |
| GameKit | 4,970 | 0 | 4,970 | 0.0% | 0/4970 | complete |
| GameplayKit | 448 | 0 | 448 | 0.0% | 0/448 | complete |
| GameSave | 51 | 0 | 51 | 0.0% | 0/51 | complete |
| GeoToolbox | 24 | 0 | 24 | 0.0% | 0/24 | complete |
| GLKit | 183 | 0 | 183 | 0.0% | 0/183 | complete |
| GLUT | 127 | 0 | 127 | 0.0% | 0/127 | complete |
| GroupActivities | 196 | 0 | 196 | 0.0% | 0/196 | complete |
| GSS | 82 | 48 | 34 | 58.5% | 0/82 | complete |
| HealthKit | 1,818 | 0 | 1,818 | 0.0% | 0/1818 | complete |
| Hypervisor | 89 | 0 | 89 | 0.0% | 0/89 | complete |
| i18n/libBIG5 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libDECHanyu | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libDECKanji | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libEUC | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libEUCTW | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libGBK2K | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libHZ | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libiconv_none | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libiconv_std | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libISO2022 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libJOHAB | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_646 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_none | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_parallel | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_serial | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_std | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libmapper_zone | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libMSKanji | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libUES | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libUTF1632 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libUTF7 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libUTF8 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libUTF8MAC | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libVIQR | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| i18n/libZW | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ICADevices | 216 | 193 | 23 | 89.4% | 146/216 | complete |
| IdentityDocumentServices | 56 | 0 | 56 | 0.0% | 0/56 | complete |
| IdentityDocumentServicesUI | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| IdentityLookup | 41 | 0 | 41 | 0.0% | 0/41 | complete |
| ImageCaptureCore | 233 | 233 | 0 | 100.0% | 51/233 | complete |
| ImageIO | 808 | 808 | 0 | 100.0% | 750/808 | complete |
| ImagePlayground | 105 | 0 | 105 | 0.0% | 0/105 | complete |
| ImmersiveMediaSupport | 310 | 0 | 310 | 0.0% | 0/310 | complete |
| InputMethodKit | 289 | 0 | 289 | 0.0% | 0/289 | complete |
| InstallerPlugins | 59 | 0 | 59 | 0.0% | 0/59 | complete |
| InstantMessage | 101 | 0 | 101 | 0.0% | 0/101 | complete |
| Intents | 1,092 | 571 | 521 | 52.3% | 0/1092 | complete |
| IntentsUI | 32 | 0 | 32 | 0.0% | 0/32 | complete |
| introspection/libdispatch | 321 | 0 | 321 | 0.0% | 0/321 | complete |
| introspection/libsystem_pthread | 152 | 0 | 152 | 0.0% | 0/152 | complete |
| IOBluetooth | 826 | 254 | 572 | 30.8% | 61/826 | complete |
| IOBluetoothUI | 108 | 35 | 73 | 32.4% | 0/108 | complete |
| IOKit | 392 | 352 | 40 | 89.8% | 2/392 | complete |
| IOSurface | 126 | 121 | 5 | 96.0% | 33/126 | complete |
| IOUSBHost | 204 | 0 | 204 | 0.0% | 0/204 | complete |
| iTunesLibrary | 221 | 0 | 221 | 0.0% | 0/221 | complete |
| JavaNativeFoundation | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| JavaRuntimeSupport | 81 | 0 | 81 | 0.0% | 0/81 | complete |
| JavaScriptCore | 230 | 230 | 0 | 100.0% | 0/230 | complete |
| Kerberos | 418 | 0 | 418 | 0.0% | 0/418 | complete |
| Kernel | 1 | 0 | 1 | incomplete | 0/1 | incomplete |
| KernelManagement | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| LatentSemanticMapping | 30 | 0 | 30 | 0.0% | 0/30 | complete |
| LDAP | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libAccessibility | 343 | 1 | 342 | 0.3% | 0/343 | complete |
| libAccessibilityBaseImplementations | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libAccountPolicyTranslation | 58 | 0 | 58 | 0.0% | 0/58 | complete |
| libAHTRestore | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libAmber | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libamsupport | 493 | 0 | 493 | 0.0% | 0/493 | complete |
| libapp_launch_measurement | 22 | 0 | 22 | 0.0% | 0/22 | complete |
| libapple_nghttp2 | 182 | 0 | 182 | 0.0% | 0/182 | complete |
| libAppleArchive | 232 | 0 | 232 | 0.0% | 0/232 | complete |
| libAppleEXR | 65 | 0 | 65 | 0.0% | 0/65 | complete |
| libAppleSSE | 16 | 0 | 16 | 0.0% | 0/16 | complete |
| libAppleSSEExt | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libAppletTranslationLibrary | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libapr-1 | 510 | 0 | 510 | 0.0% | 0/510 | complete |
| libapr-1.0 | 510 | 0 | 510 | 0.0% | 0/510 | complete |
| libaprutil-1 | 292 | 0 | 292 | 0.0% | 0/292 | complete |
| libaprutil-1.0 | 292 | 0 | 292 | 0.0% | 0/292 | complete |
| libarchive | 425 | 0 | 425 | 0.0% | 0/425 | complete |
| libarchive.2 | 425 | 0 | 425 | 0.0% | 0/425 | complete |
| libATCommandStudioDynamic | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| libate | 19 | 0 | 19 | 0.0% | 0/19 | complete |
| libAudioDSPCore | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libAudioIssueDetector | 39 | 0 | 39 | 0.0% | 0/39 | complete |
| libAudioStatistics | 71 | 0 | 71 | 0.0% | 0/71 | complete |
| libAudioToolboxUtility | 29 | 0 | 29 | 0.0% | 0/29 | complete |
| libauditd | 18 | 0 | 18 | 0.0% | 0/18 | complete |
| libauditd.0 | 18 | 0 | 18 | 0.0% | 0/18 | complete |
| libauthinstall | 753 | 0 | 753 | 0.0% | 0/753 | complete |
| libaxis | 298 | 0 | 298 | 0.0% | 0/298 | complete |
| libAXSafeCategoryBundle | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| libAXSpeechManager | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| libBacktraceRecording | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libBASupport | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libblas | 1,464 | 1,220 | 244 | 83.3% | 0/1464 | complete |
| libBootCacheLib | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| libbootpolicy | 105 | 0 | 105 | 0.0% | 0/105 | complete |
| libboringssl | 447 | 0 | 447 | 0.0% | 0/447 | complete |
| libBSDPClient | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| libBSDPClient.A | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| libbsm | 180 | 180 | 0 | 100.0% | 0/180 | complete |
| libbsm.0 | 180 | 180 | 0 | 100.0% | 0/180 | complete |
| libbz2 | 24 | 24 | 0 | 100.0% | 0/24 | complete |
| libbz2.1.0 | 24 | 24 | 0 | 100.0% | 0/24 | complete |
| libbz2.1.0.8 | 24 | 24 | 0 | 100.0% | 0/24 | complete |
| libc | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libc++ | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libc++.1 | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libc++abi | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libcache | 34 | 34 | 0 | 100.0% | 0/34 | complete |
| libcblas | 1,464 | 1,220 | 244 | 83.3% | 0/1464 | complete |
| libchannel | 32 | 0 | 32 | 0.0% | 0/32 | complete |
| libcharset | 2 | 2 | 0 | 100.0% | 0/2 | complete |
| libcharset.1 | 2 | 2 | 0 | 100.0% | 0/2 | complete |
| libCheckFix | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libChineseTokenizer | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| libclapack | 9,998 | 9,990 | 8 | 99.9% | 0/9998 | complete |
| libcmark-gfm | 223 | 0 | 223 | 0.0% | 0/223 | complete |
| libcmph | 32 | 0 | 32 | 0.0% | 0/32 | complete |
| libcodedirectory | 39 | 0 | 39 | 0.0% | 0/39 | complete |
| libcommonCrypto | 245 | 245 | 0 | 100.0% | 0/245 | complete |
| libcompiler_rt | 6 | 6 | 0 | 100.0% | 0/6 | complete |
| libcompression | 54 | 7 | 47 | 13.0% | 0/54 | complete |
| libcopyfile | 11 | 11 | 0 | 100.0% | 0/11 | complete |
| libcorecrypto | 1,092 | 1,092 | 0 | 100.0% | 0/1092 | complete |
| libcorecrypto_noasm | 1,073 | 0 | 1,073 | 0.0% | 0/1073 | complete |
| libcorecrypto_trace | 1,092 | 0 | 1,092 | 0.0% | 0/1092 | complete |
| libCoreEntitlements | 62 | 0 | 62 | 0.0% | 0/62 | complete |
| libCoreEntitlements_V2 | 53 | 0 | 53 | 0.0% | 0/53 | complete |
| libCoreRepairState | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libcoreroutine | 1,631 | 0 | 1,631 | 0.0% | 0/1631 | complete |
| libCoreStorage | 68 | 0 | 68 | 0.0% | 0/68 | complete |
| libcoretls | 143 | 0 | 143 | 0.0% | 0/143 | complete |
| libcoretls_cfhelpers | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| libCRFSuite | 152 | 0 | 152 | 0.0% | 0/152 | complete |
| libCRFSuite0.12 | 152 | 0 | 152 | 0.0% | 0/152 | complete |
| libcryptex | 161 | 0 | 161 | 0.0% | 0/161 | complete |
| libcryptex_core | 147 | 0 | 147 | 0.0% | 0/147 | complete |
| libcryptex_interface | 68 | 0 | 68 | 0.0% | 0/68 | complete |
| libcryptex_trampoline | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libcsfde | 75 | 0 | 75 | 0.0% | 0/75 | complete |
| libCTGreenTeaLogger | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| libcupolicy | 10 | 0 | 10 | 0.0% | 0/10 | complete |
| libcups | 451 | 451 | 0 | 100.0% | 0/451 | complete |
| libcups.2 | 451 | 451 | 0 | 100.0% | 0/451 | complete |
| libcupsimage | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| libcupsimage.2 | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| libcurl | 93 | 0 | 93 | 0.0% | 0/93 | complete |
| libcurl.3 | 93 | 0 | 93 | 0.0% | 0/93 | complete |
| libcurl.4 | 93 | 0 | 93 | 0.0% | 0/93 | complete |
| libcurses | 764 | 764 | 0 | 100.0% | 0/764 | complete |
| libdbm | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libDHCPServer | 18 | 0 | 18 | 0.0% | 0/18 | complete |
| libDHCPServer.A | 18 | 0 | 18 | 0.0% | 0/18 | complete |
| libDiagnosticMessagesClient | 12 | 12 | 0 | 100.0% | 0/12 | complete |
| libDiskUnlock | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libdispatch | 312 | 312 | 0 | 100.0% | 0/312 | complete |
| libDisplayWarpSupport | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libdl | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libdns_services | 99 | 0 | 99 | 0.0% | 0/99 | complete |
| libdpfu | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| libdscsym | 10 | 0 | 10 | 0.0% | 0/10 | complete |
| libdtrace | 93 | 0 | 93 | 0.0% | 0/93 | complete |
| libdyld | 121 | 121 | 0 | 100.0% | 0/121 | complete |
| libeasyperf | 55 | 0 | 55 | 0.0% | 0/55 | complete |
| libedit | 145 | 145 | 0 | 100.0% | 0/145 | complete |
| libedit.2 | 145 | 145 | 0 | 100.0% | 0/145 | complete |
| libedit.3 | 145 | 145 | 0 | 100.0% | 0/145 | complete |
| libedit.3.0 | 145 | 145 | 0 | 100.0% | 0/145 | complete |
| libemptyRecovery | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libEndpointSecurity | 62 | 0 | 62 | 0.0% | 0/62 | complete |
| libEndpointSecuritySystem | 43 | 2 | 41 | 4.7% | 0/43 | complete |
| libenergytrace | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| libexpat | 71 | 0 | 71 | 0.0% | 0/71 | complete |
| libexpat.1 | 71 | 0 | 71 | 0.0% | 0/71 | complete |
| libexslt | 17 | 17 | 0 | 100.0% | 0/17 | complete |
| libexslt.0 | 17 | 17 | 0 | 100.0% | 0/17 | complete |
| libf77lapack | 9,998 | 9,990 | 8 | 99.9% | 0/9998 | complete |
| libfakelink | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| libFDR | 293 | 0 | 293 | 0.0% | 0/293 | complete |
| libFDR_osx | 293 | 0 | 293 | 0.0% | 0/293 | complete |
| libFDRDecode | 58 | 0 | 58 | 0.0% | 0/58 | complete |
| libffi | 39 | 0 | 39 | 0.0% | 0/39 | complete |
| libffi-trampolines | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libform | 81 | 0 | 81 | 0.0% | 0/81 | complete |
| libform.5.4 | 81 | 0 | 81 | 0.0% | 0/81 | complete |
| libFosl_dynamic | 54 | 0 | 54 | 0.0% | 0/54 | complete |
| libgcc_s.1 | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libgermantok | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libgmalloc | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libheimdal-asn1 | 124 | 0 | 124 | 0.0% | 0/124 | complete |
| libheimdalasn1 | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| libhunspell-1.2 | 31 | 0 | 31 | 0.0% | 0/31 | complete |
| libhunspell-1.2.0 | 31 | 0 | 31 | 0.0% | 0/31 | complete |
| libhunspell-1.2.0.0.0 | 31 | 0 | 31 | 0.0% | 0/31 | complete |
| libhvf | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| libhwtrace | 193 | 0 | 193 | 0.0% | 0/193 | complete |
| libIASAuthReboot | 15 | 0 | 15 | 0.0% | 0/15 | complete |
| libIASUnifiedProgress | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| libiconv | 10 | 10 | 0 | 100.0% | 0/10 | complete |
| libiconv.2 | 10 | 10 | 0 | 100.0% | 0/10 | complete |
| libicucore | 1,748 | 1,748 | 0 | 100.0% | 0/1748 | complete |
| libicucore.A | 1,748 | 1,748 | 0 | 100.0% | 0/1748 | complete |
| libimage4 | 77 | 0 | 77 | 0.0% | 0/77 | complete |
| libimg4 | 77 | 0 | 77 | 0.0% | 0/77 | complete |
| libInFieldCollection | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libinfo | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libInterpreterSecurity | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| libIOAccessoryManager | 127 | 0 | 127 | 0.0% | 0/127 | complete |
| libiodbc | 154 | 0 | 154 | 0.0% | 0/154 | complete |
| libiodbc.2 | 154 | 0 | 154 | 0.0% | 0/154 | complete |
| libiodbc.2.1.18 | 154 | 0 | 154 | 0.0% | 0/154 | complete |
| libiodbcinst | 52 | 0 | 52 | 0.0% | 0/52 | complete |
| libiodbcinst.2 | 52 | 0 | 52 | 0.0% | 0/52 | complete |
| libiodbcinst.2.1.18 | 52 | 0 | 52 | 0.0% | 0/52 | complete |
| libIOGTrace | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| libIOReport | 62 | 0 | 62 | 0.0% | 0/62 | complete |
| libipconfig | 33 | 0 | 33 | 0.0% | 0/33 | complete |
| libipsec | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| libipsec.A | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| libKernelCollectionBuilder | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| libkeymgr | 2 | 2 | 0 | 100.0% | 0/2 | complete |
| libktrace | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libkxld | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| liblangid | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| liblapack | 9,998 | 9,990 | 8 | 99.9% | 0/9998 | complete |
| liblaunch | 83 | 0 | 83 | 0.0% | 0/83 | complete |
| libLaunchServicesSupport | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libLeaksAtExit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libLogRedirect | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| liblzma | 107 | 107 | 0 | 100.0% | 0/107 | complete |
| liblzma.5 | 107 | 107 | 0 | 100.0% | 0/107 | complete |
| libm | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libmacho | 90 | 90 | 0 | 100.0% | 0/90 | complete |
| libMainThreadChecker | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libManagedConfigurationFiles | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libmarisa | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libMatch | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| libMatch.1 | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| libmathCommon | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libmathCommon.A | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libmd | 51 | 51 | 0 | 100.0% | 0/51 | complete |
| libmdns | 218 | 0 | 218 | 0.0% | 0/218 | complete |
| libmecab | 82 | 0 | 82 | 0.0% | 0/82 | complete |
| libmecabra | 281 | 0 | 281 | 0.0% | 0/281 | complete |
| libMemoryResourceException | 21 | 0 | 21 | 0.0% | 0/21 | complete |
| libmenu | 64 | 0 | 64 | 0.0% | 0/64 | complete |
| libmenu.5.4 | 64 | 0 | 64 | 0.0% | 0/64 | complete |
| libmis | 154 | 0 | 154 | 0.0% | 0/154 | complete |
| libMobileGestalt | 1,111 | 12 | 1,099 | 1.1% | 0/1111 | complete |
| libmorphun | 118 | 0 | 118 | 0.0% | 0/118 | complete |
| libmrc | 55 | 0 | 55 | 0.0% | 0/55 | complete |
| libMTLHud | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libmx | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libmx.A | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libncurses | 764 | 764 | 0 | 100.0% | 0/764 | complete |
| libncurses.5 | 764 | 764 | 0 | 100.0% | 0/764 | complete |
| libncurses.5.4 | 764 | 764 | 0 | 100.0% | 0/764 | complete |
| libnetquality | 23 | 0 | 23 | 0.0% | 0/23 | complete |
| libnetsnmp | 1,013 | 0 | 1,013 | 0.0% | 0/1013 | complete |
| libnetsnmp.25 | 1,013 | 0 | 1,013 | 0.0% | 0/1013 | complete |
| libnetsnmpagent | 629 | 0 | 629 | 0.0% | 0/629 | complete |
| libnetsnmpagent.25 | 629 | 0 | 629 | 0.0% | 0/629 | complete |
| libnetsnmphelpers | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libnetsnmphelpers.25 | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libnetsnmpmibs | 806 | 0 | 806 | 0.0% | 0/806 | complete |
| libnetsnmpmibs.25 | 806 | 0 | 806 | 0.0% | 0/806 | complete |
| libnetsnmptrapd | 40 | 0 | 40 | 0.0% | 0/40 | complete |
| libnetsnmptrapd.25 | 40 | 0 | 40 | 0.0% | 0/40 | complete |
| libnetworkextension | 97 | 0 | 97 | 0.0% | 0/97 | complete |
| libNFC_Comet | 231 | 0 | 231 | 0.0% | 0/231 | complete |
| libNFC_HAL | 135 | 0 | 135 | 0.0% | 0/135 | complete |
| libnfrestore | 18 | 0 | 18 | 0.0% | 0/18 | complete |
| libnfshared | 121 | 0 | 121 | 0.0% | 0/121 | complete |
| libnfstorage | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libnwswifttls | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| libobjc | 381 | 381 | 0 | 100.0% | 0/381 | complete |
| libobjc.A | 381 | 381 | 0 | 100.0% | 0/381 | complete |
| libodaccesstoken | 36 | 0 | 36 | 0.0% | 0/36 | complete |
| libodfde | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libodmodule | 590 | 0 | 590 | 0.0% | 0/590 | complete |
| libpam | 47 | 47 | 0 | 100.0% | 0/47 | complete |
| libpam.1 | 28 | 28 | 0 | 100.0% | 0/28 | complete |
| libpam.2 | 47 | 47 | 0 | 100.0% | 0/47 | complete |
| libpanel | 15 | 0 | 15 | 0.0% | 0/15 | complete |
| libpanel.5.4 | 15 | 0 | 15 | 0.0% | 0/15 | complete |
| libParallelCompression | 75 | 0 | 75 | 0.0% | 0/75 | complete |
| libpartition2_dynamic | 33 | 0 | 33 | 0.0% | 0/33 | complete |
| libpcap | 200 | 0 | 200 | 0.0% | 0/200 | complete |
| libpcap.A | 200 | 0 | 200 | 0.0% | 0/200 | complete |
| libpcre | 31 | 0 | 31 | 0.0% | 0/31 | complete |
| libpcre.0 | 31 | 0 | 31 | 0.0% | 0/31 | complete |
| libpcre2-8 | 73 | 0 | 73 | 0.0% | 0/73 | complete |
| libpcre2-8.0 | 73 | 0 | 73 | 0.0% | 0/73 | complete |
| libpcre2-posix | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libpcre2-posix.3 | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libpcreposix | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libpcreposix.0 | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libperfcheck | 55 | 0 | 55 | 0.0% | 0/55 | complete |
| libpmenergy | 7 | 7 | 0 | 100.0% | 0/7 | complete |
| libpmsample | 22 | 6 | 16 | 27.3% | 0/22 | complete |
| libPN548_API | 115 | 0 | 115 | 0.0% | 0/115 | complete |
| libpoll | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libPPM | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| libPPMDataModel | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| libprequelite | 10 | 0 | 10 | 0.0% | 0/10 | complete |
| libproc | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libpthread | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libQMIParserDynamic | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libquarantine | 32 | 32 | 0 | 100.0% | 0/32 | complete |
| libquic | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| libquit | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| libramrod | 598 | 0 | 598 | 0.0% | 0/598 | complete |
| librdma | 0 | 0 | 0 | incomplete | 0/0 | incomplete |
| libreadline | 145 | 145 | 0 | 100.0% | 0/145 | complete |
| librealtime_safety | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| libremovefile | 7 | 7 | 0 | 100.0% | 0/7 | complete |
| libresolv | 147 | 147 | 0 | 100.0% | 0/147 | complete |
| libresolv.9 | 147 | 147 | 0 | 100.0% | 0/147 | complete |
| libReverseProxyDevice | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| libRPAC | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| librpcsvc | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libruby | 948 | 0 | 948 | 0.0% | 0/948 | complete |
| libruby.2.6 | 948 | 0 | 948 | 0.0% | 0/948 | complete |
| libsandbox | 27 | 9 | 18 | 33.3% | 0/27 | complete |
| libsandbox.1 | 27 | 9 | 18 | 33.3% | 0/27 | complete |
| libsasl2 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsasl2.2 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsasl2.2.0.1 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsasl2.2.0.15 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsasl2.2.0.21 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsasl2.2.0.22 | 66 | 0 | 66 | 0.0% | 0/66 | complete |
| libsbuf | 29 | 29 | 0 | 100.0% | 0/29 | complete |
| libSCLM | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libScreenReader | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libSecureMAHelper | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libskit | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libSLAMDynamic | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libSMC | 139 | 0 | 139 | 0.0% | 0/139 | complete |
| libSoftwareUpdateSSO | 15 | 0 | 15 | 0.0% | 0/15 | complete |
| libSpatial | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libspindump | 24 | 0 | 24 | 0.0% | 0/24 | complete |
| libsqlite3 | 356 | 339 | 17 | 95.2% | 0/356 | complete |
| libsqlite3.0 | 356 | 339 | 17 | 95.2% | 0/356 | complete |
| libsysdiagnose | 21 | 0 | 21 | 0.0% | 0/21 | complete |
| libsysmon | 31 | 31 | 0 | 100.0% | 0/31 | complete |
| libSystem | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libSystem.B | 7,267 | 6,594 | 673 | 90.7% | 0/7267 | complete |
| libsystem_asl | 205 | 205 | 0 | 100.0% | 0/205 | complete |
| libsystem_blocks | 1 | 1 | 0 | 100.0% | 0/1 | complete |
| libsystem_c | 1,036 | 1,036 | 0 | 100.0% | 0/1036 | complete |
| libsystem_collections | 57 | 57 | 0 | 100.0% | 0/57 | complete |
| libsystem_configuration | 29 | 29 | 0 | 100.0% | 0/29 | complete |
| libsystem_containermanager | 383 | 383 | 0 | 100.0% | 0/383 | complete |
| libsystem_coreservices | 6 | 6 | 0 | 100.0% | 0/6 | complete |
| libsystem_darwin | 73 | 73 | 0 | 100.0% | 0/73 | complete |
| libsystem_darwindirectory | 3 | 3 | 0 | 100.0% | 0/3 | complete |
| libsystem_dnssd | 61 | 61 | 0 | 100.0% | 0/61 | complete |
| libsystem_eligibility | 16 | 16 | 0 | 100.0% | 0/16 | complete |
| libsystem_featureflags | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libsystem_info | 416 | 416 | 0 | 100.0% | 0/416 | complete |
| libsystem_kernel | 1,221 | 1,221 | 0 | 100.0% | 0/1221 | complete |
| libsystem_m | 270 | 270 | 0 | 100.0% | 0/270 | complete |
| libsystem_malloc | 110 | 110 | 0 | 100.0% | 0/110 | complete |
| libsystem_networkextension | 180 | 180 | 0 | 100.0% | 0/180 | complete |
| libsystem_notify | 22 | 22 | 0 | 100.0% | 0/22 | complete |
| libsystem_platform | 101 | 101 | 0 | 100.0% | 0/101 | complete |
| libsystem_pthread | 152 | 152 | 0 | 100.0% | 0/152 | complete |
| libsystem_sandbox | 161 | 161 | 0 | 100.0% | 0/161 | complete |
| libsystem_sanitizers | 5 | 5 | 0 | 100.0% | 0/5 | complete |
| libsystem_secinit | 4 | 4 | 0 | 100.0% | 0/4 | complete |
| libsystem_symptoms | 7 | 7 | 0 | 100.0% | 0/7 | complete |
| libsystem_trace | 105 | 105 | 0 | 100.0% | 0/105 | complete |
| libsystem_trial | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libsystemstats | 67 | 0 | 67 | 0.0% | 0/67 | complete |
| libtailspin | 214 | 0 | 214 | 0.0% | 0/214 | complete |
| libTelephonyCapabilities | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| libTelephonyDebugDynamic | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| libTelephonyIOKitDynamic | 25 | 0 | 25 | 0.0% | 0/25 | complete |
| libTelephonyUtilDynamic | 73 | 0 | 73 | 0.0% | 0/73 | complete |
| libtermcap | 764 | 764 | 0 | 100.0% | 0/764 | complete |
| libThaiTokenizer | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| libtidy | 297 | 0 | 297 | 0.0% | 0/297 | complete |
| libtidy.A | 297 | 0 | 297 | 0.0% | 0/297 | complete |
| libTLE | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libtzupdate | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libunc | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| libUniversalAccess | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| libunwind | 16 | 16 | 0 | 100.0% | 0/16 | complete |
| libUSBCfwflasher | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| libusrtcp | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libutil | 21 | 21 | 0 | 100.0% | 0/21 | complete |
| libutil1.0 | 21 | 21 | 0 | 100.0% | 0/21 | complete |
| libxar | 205 | 0 | 205 | 0.0% | 0/205 | complete |
| libxar.1 | 205 | 0 | 205 | 0.0% | 0/205 | complete |
| libXARSigner | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| libxcselect | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| libxml2 | 1,653 | 1,653 | 0 | 100.0% | 0/1653 | complete |
| libxml2.2 | 1,653 | 1,653 | 0 | 100.0% | 0/1653 | complete |
| libxo | 128 | 128 | 0 | 100.0% | 0/128 | complete |
| libxpc | 673 | 0 | 673 | 0.0% | 0/673 | complete |
| libxpc_datastores | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| libXplugin | 56 | 0 | 56 | 0.0% | 0/56 | complete |
| libXplugin.1 | 56 | 0 | 56 | 0.0% | 0/56 | complete |
| libxslt | 251 | 251 | 0 | 100.0% | 0/251 | complete |
| libxslt.1 | 251 | 251 | 0 | 100.0% | 0/251 | complete |
| libz | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1.1.3 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1.2.11 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1.2.12 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1.2.5 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| libz.1.2.8 | 81 | 81 | 0 | 100.0% | 0/81 | complete |
| LightweightCodeRequirements | 238 | 0 | 238 | 0.0% | 0/238 | complete |
| LinkPresentation | 145 | 19 | 126 | 13.1% | 1/145 | complete |
| LiveCommunicationKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| LocalAuthentication | 133 | 25 | 108 | 18.8% | 2/133 | complete |
| LocalAuthentication/DaemonUtils | 26 | 0 | 26 | 0.0% | 0/26 | complete |
| LocalAuthentication/MechanismBase | 21 | 0 | 21 | 0.0% | 0/21 | complete |
| LocalAuthentication/ModuleBase | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| LocalAuthentication/SharedUtils | 22 | 0 | 22 | 0.0% | 0/22 | complete |
| LocalAuthenticationEmbeddedUI | 9 | 5 | 4 | 55.6% | 0/9 | complete |
| log/liblog_AppStoreDaemon | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| log/liblog_coreacc | 17 | 0 | 17 | 0.0% | 0/17 | complete |
| log/liblog_geo | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| log/liblog_location | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| log/liblog_mdns | 40 | 0 | 40 | 0.0% | 0/40 | complete |
| log/liblog_mdnsresponder | 37 | 0 | 37 | 0.0% | 0/37 | complete |
| log/liblog_network | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| log/liblog_odtypes | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| log/liblog_signpost | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| log/liblog_signpost.description | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| log/liblog_signpost.telemetry | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| log/liblog_sonic | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| log/liblog_srp | 37 | 0 | 37 | 0.0% | 0/37 | complete |
| log/liblog_SystemConfiguration | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| MailKit | 135 | 0 | 135 | 0.0% | 0/135 | complete |
| ManagedAppDistribution | 93 | 0 | 93 | 0.0% | 0/93 | complete |
| ManagedSettings | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| MapKit | 845 | 0 | 845 | 0.0% | 0/845 | complete |
| Matter | 18,058 | 0 | 18,058 | 0.0% | 0/18058 | complete |
| MatterSupport | 138 | 0 | 138 | 0.0% | 0/138 | complete |
| MediaAccessibility | 53 | 31 | 22 | 58.5% | 0/53 | complete |
| MediaExtension | 205 | 0 | 205 | 0.0% | 0/205 | complete |
| MediaLibrary | 187 | 0 | 187 | 0.0% | 0/187 | complete |
| MediaPlayer | 630 | 171 | 459 | 27.1% | 0/630 | complete |
| MediaToolbox | 30 | 0 | 30 | 0.0% | 0/30 | complete |
| Message | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| Metal | 2,204 | 1,699 | 505 | 77.1% | 37/2204 | complete |
| MetalFX | 234 | 0 | 234 | 0.0% | 0/234 | complete |
| MetalKit | 105 | 79 | 26 | 75.2% | 17/105 | complete |
| MetalPerformancePrimitives | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| MetalPerformanceShaders | 2,675 | 0 | 2,675 | 0.0% | 0/2675 | complete |
| MetalPerformanceShaders/MPSBenchmarkLoop | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| MetalPerformanceShaders/MPSCore | 255 | 0 | 255 | 0.0% | 0/255 | complete |
| MetalPerformanceShaders/MPSFunctions | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| MetalPerformanceShaders/MPSHost | 28 | 0 | 28 | 0.0% | 0/28 | complete |
| MetalPerformanceShaders/MPSImage | 256 | 0 | 256 | 0.0% | 0/256 | complete |
| MetalPerformanceShaders/MPSMatrix | 106 | 0 | 106 | 0.0% | 0/106 | complete |
| MetalPerformanceShaders/MPSNDArray | 340 | 0 | 340 | 0.0% | 0/340 | complete |
| MetalPerformanceShaders/MPSNeuralNetwork | 1,541 | 0 | 1,541 | 0.0% | 0/1541 | complete |
| MetalPerformanceShaders/MPSRayIntersector | 136 | 0 | 136 | 0.0% | 0/136 | complete |
| MetalPerformanceShadersGraph | 653 | 0 | 653 | 0.0% | 0/653 | complete |
| MetricKit | 205 | 0 | 205 | 0.0% | 0/205 | complete |
| MLCompute | 573 | 0 | 573 | 0.0% | 0/573 | complete |
| ModelIO | 688 | 0 | 688 | 0.0% | 0/688 | complete |
| MultipeerConnectivity | 74 | 0 | 74 | 0.0% | 0/74 | complete |
| MusicKit | 1,370 | 0 | 1,370 | 0.0% | 0/1370 | complete |
| NaturalLanguage | 265 | 0 | 265 | 0.0% | 0/265 | complete |
| NearbyInteraction | 76 | 0 | 76 | 0.0% | 0/76 | complete |
| NetFS | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| Network | 1,802 | 1,747 | 55 | 96.9% | 4/1802 | complete |
| NetworkExtension | 2,535 | 1,443 | 1,092 | 56.9% | 0/2535 | complete |
| NotificationCenter | 38 | 0 | 38 | 0.0% | 0/38 | complete |
| OpenAL | 98 | 0 | 98 | 0.0% | 0/98 | complete |
| OpenCL | 142 | 0 | 142 | 0.0% | 0/142 | complete |
| OpenDirectory | 629 | 510 | 119 | 81.1% | 395/629 | complete |
| OpenDirectory/CFOpenDirectory | 463 | 404 | 59 | 87.3% | 387/463 | complete |
| OpenGL | 1,408 | 1,293 | 115 | 91.8% | 0/1408 | complete |
| OpenGL/libGL | 1,278 | 1,218 | 60 | 95.3% | 0/1278 | complete |
| OpenGL/libGLU | 80 | 24 | 56 | 30.0% | 0/80 | complete |
| OSAKit | 170 | 99 | 71 | 58.2% | 19/170 | complete |
| OSLog | 46 | 0 | 46 | 0.0% | 0/46 | complete |
| PaperKit | 160 | 0 | 160 | 0.0% | 0/160 | complete |
| ParavirtualizedGraphics | 64 | 0 | 64 | 0.0% | 0/64 | complete |
| PassKit | 490 | 0 | 490 | 0.0% | 0/490 | complete |
| PCSC | 62 | 0 | 62 | 0.0% | 0/62 | complete |
| PDFKit | 563 | 551 | 12 | 97.9% | 0/563 | complete |
| PencilKit | 297 | 0 | 297 | 0.0% | 0/297 | complete |
| PermissionKit | 109 | 0 | 109 | 0.0% | 0/109 | complete |
| PHASE | 363 | 0 | 363 | 0.0% | 0/363 | complete |
| Photos | 630 | 0 | 630 | 0.0% | 0/630 | complete |
| PhotosUI | 275 | 0 | 275 | 0.0% | 0/275 | complete |
| PreferencePanes | 50 | 0 | 50 | 0.0% | 0/50 | complete |
| ProximityReaderStub | 2 | 0 | 2 | 0.0% | 0/2 | complete |
| PushKit | 21 | 0 | 21 | 0.0% | 0/21 | complete |
| PushToTalk | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| QTKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| Quartz | 5,351 | 3,913 | 1,438 | 73.1% | 0/5351 | complete |
| Quartz/ImageKit | 378 | 148 | 230 | 39.2% | 86/378 | complete |
| Quartz/QuartzComposer | 747 | 0 | 747 | 0.0% | 0/747 | complete |
| Quartz/QuartzFilters | 33 | 29 | 4 | 87.9% | 8/33 | complete |
| QuartzCore | 3,441 | 3,079 | 362 | 89.5% | 556/3441 | complete |
| QuickLook | 74 | 29 | 45 | 39.2% | 18/74 | complete |
| QuickLookThumbnailing | 58 | 20 | 38 | 34.5% | 1/58 | complete |
| QuickLookUI | 189 | 81 | 108 | 42.9% | 0/189 | complete |
| RealityFoundation | 4,295 | 0 | 4,295 | 0.0% | 0/4295 | complete |
| RealityKit | 4,501 | 0 | 4,501 | 0.0% | 0/4501 | complete |
| RelevanceKit | 46 | 32 | 14 | 69.6% | 0/46 | complete |
| ReplayKit | 108 | 0 | 108 | 0.0% | 0/108 | complete |
| Ruby | 948 | 0 | 948 | 0.0% | 0/948 | complete |
| SafariServices | 77 | 74 | 3 | 96.1% | 0/77 | complete |
| SafetyKit | 32 | 0 | 32 | 0.0% | 0/32 | complete |
| SceneKit | 1,271 | 0 | 1,271 | 0.0% | 0/1271 | complete |
| ScreenCaptureKit | 207 | 166 | 41 | 80.2% | 10/207 | complete |
| ScreenSaver | 35 | 0 | 35 | 0.0% | 0/35 | complete |
| ScreenTime | 27 | 0 | 27 | 0.0% | 0/27 | complete |
| ScriptingBridge | 37 | 0 | 37 | 0.0% | 0/37 | complete |
| Security | 1,858 | 1,561 | 297 | 84.0% | 1135/1858 | complete |
| SecurityFoundation | 1,890 | 1,573 | 317 | 83.2% | 0/1890 | complete |
| SecurityInterface | 2,022 | 1,686 | 336 | 83.4% | 4/2022 | complete |
| SecurityUI | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| SensitiveContentAnalysis | 28 | 0 | 28 | 0.0% | 0/28 | complete |
| SensorKit | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| ServiceManagement | 23 | 23 | 0 | 100.0% | 6/23 | complete |
| SharedWithYou | 154 | 0 | 154 | 0.0% | 0/154 | complete |
| SharedWithYouCore | 71 | 0 | 71 | 0.0% | 0/71 | complete |
| ShazamKit | 185 | 0 | 185 | 0.0% | 0/185 | complete |
| Social | 78 | 0 | 78 | 0.0% | 0/78 | complete |
| SoundAnalysis | 101 | 0 | 101 | 0.0% | 0/101 | complete |
| Speech | 503 | 0 | 503 | 0.0% | 0/503 | complete |
| SpriteKit | 853 | 531 | 322 | 62.3% | 0/853 | complete |
| ssh-keychain | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| StickerFoundation | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| StickerKit | 14 | 0 | 14 | 0.0% | 0/14 | complete |
| StoreKit | 865 | 143 | 722 | 16.5% | 15/865 | complete |
| swift/libswift_Builtin_float | 15 | 15 | 0 | 100.0% | 0/15 | complete |
| swift/libswift_Concurrency | 499 | 499 | 0 | 100.0% | 0/499 | complete |
| swift/libswift_DarwinFoundation1 | 77 | 77 | 0 | 100.0% | 0/77 | complete |
| swift/libswift_DarwinFoundation2 | 9 | 9 | 0 | 100.0% | 0/9 | complete |
| swift/libswift_DarwinFoundation3 | 4 | 4 | 0 | 100.0% | 0/4 | complete |
| swift/libswift_errno | 77 | 77 | 0 | 100.0% | 0/77 | complete |
| swift/libswift_math | 77 | 77 | 0 | 100.0% | 0/77 | complete |
| swift/libswift_RegexParser | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| swift/libswift_signal | 4 | 4 | 0 | 100.0% | 0/4 | complete |
| swift/libswift_stdio | 9 | 9 | 0 | 100.0% | 0/9 | complete |
| swift/libswift_StringProcessing | 103 | 103 | 0 | 100.0% | 0/103 | complete |
| swift/libswift_time | 9 | 9 | 0 | 100.0% | 0/9 | complete |
| swift/libswift_Volatile | 10 | 10 | 0 | 100.0% | 0/10 | complete |
| swift/libswiftAccelerate | 2,357 | 0 | 2,357 | 0.0% | 0/2357 | complete |
| swift/libswiftAppKit | 29,706 | 25,811 | 3,895 | 86.9% | 0/29706 | complete |
| swift/libswiftAppleArchive | 300 | 0 | 300 | 0.0% | 0/300 | complete |
| swift/libswiftARKit | 75 | 0 | 75 | 0.0% | 0/75 | complete |
| swift/libswiftAVFoundation | 1,085 | 602 | 483 | 55.5% | 0/1085 | complete |
| swift/libswiftCallKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| swift/libswiftCompatibilitySpan | 461 | 461 | 0 | 100.0% | 0/461 | complete |
| swift/libswiftCompression | 28 | 28 | 0 | 100.0% | 0/28 | complete |
| swift/libswiftContacts | 828 | 557 | 271 | 67.3% | 0/828 | complete |
| swift/libswiftCore | 4,847 | 4,847 | 0 | 100.0% | 0/4847 | complete |
| swift/libswiftCoreAudio | 281 | 281 | 0 | 100.0% | 0/281 | complete |
| swift/libswiftCoreData | 1,026 | 749 | 277 | 73.0% | 0/1026 | complete |
| swift/libswiftCoreFoundation | 79 | 79 | 0 | 100.0% | 0/79 | complete |
| swift/libswiftCoreGraphics | 1,176 | 1,079 | 97 | 91.8% | 0/1176 | complete |
| swift/libswiftCoreImage | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| swift/libswiftCoreLocation | 76 | 76 | 0 | 100.0% | 0/76 | complete |
| swift/libswiftCoreMedia | 1,203 | 1,203 | 0 | 100.0% | 0/1203 | complete |
| swift/libswiftCoreMediaIO | 11 | 0 | 11 | 0.0% | 0/11 | complete |
| swift/libswiftCoreMIDI | 113 | 113 | 0 | 100.0% | 0/113 | complete |
| swift/libswiftCoreML | 914 | 524 | 390 | 57.3% | 0/914 | complete |
| swift/libswiftCryptoTokenKit | 222 | 107 | 115 | 48.2% | 0/222 | complete |
| swift/libswiftDarwin | 229 | 229 | 0 | 100.0% | 0/229 | complete |
| swift/libswiftDataDetection | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| swift/libswiftDemangle | 5 | 0 | 5 | 0.0% | 0/5 | complete |
| swift/libswiftDispatch | 332 | 332 | 0 | 100.0% | 0/332 | complete |
| swift/libswiftDistributed | 111 | 111 | 0 | 100.0% | 0/111 | complete |
| swift/libswiftExtensionFoundation | 111 | 0 | 111 | 0.0% | 0/111 | complete |
| swift/libswiftExtensionKit | 151 | 0 | 151 | 0.0% | 0/151 | complete |
| swift/libswiftFileProvider | 391 | 0 | 391 | 0.0% | 0/391 | complete |
| swift/libswiftFoundation | 13,974 | 13,082 | 892 | 93.6% | 0/13974 | complete |
| swift/libswiftGameplayKit | 6 | 0 | 6 | 0.0% | 0/6 | complete |
| swift/libswiftGLKit | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| swift/libswiftHealthKit | 1,818 | 0 | 1,818 | 0.0% | 0/1818 | complete |
| swift/libswiftIntents | 21 | 21 | 0 | 100.0% | 0/21 | complete |
| swift/libswiftIOKit | 52 | 52 | 0 | 100.0% | 0/52 | complete |
| swift/libswiftMapKit | 9 | 0 | 9 | 0.0% | 0/9 | complete |
| swift/libswiftMetal | 142 | 142 | 0 | 100.0% | 0/142 | complete |
| swift/libswiftMetalKit | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| swift/libswiftMLCompute | 70 | 0 | 70 | 0.0% | 0/70 | complete |
| swift/libswiftModelIO | 51 | 0 | 51 | 0.0% | 0/51 | complete |
| swift/libswiftNaturalLanguage | 25 | 0 | 25 | 0.0% | 0/25 | complete |
| swift/libswiftNearbyInteraction | 76 | 0 | 76 | 0.0% | 0/76 | complete |
| swift/libswiftObjectiveC | 27 | 27 | 0 | 100.0% | 0/27 | complete |
| swift/libswiftObservation | 22 | 22 | 0 | 100.0% | 0/22 | complete |
| swift/libswiftOpenCL | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| swift/libswiftos | 217 | 217 | 0 | 100.0% | 0/217 | complete |
| swift/libswiftOSLog | 9 | 9 | 0 | 100.0% | 0/9 | complete |
| swift/libswiftPassKit | 26 | 0 | 26 | 0.0% | 0/26 | complete |
| swift/libswiftPhotos | 630 | 0 | 630 | 0.0% | 0/630 | complete |
| swift/libswiftPhotosUI | 275 | 0 | 275 | 0.0% | 0/275 | complete |
| swift/libswiftQuartzCore | 3 | 3 | 0 | 100.0% | 0/3 | complete |
| swift/libswiftQuickLookUI | 4 | 4 | 0 | 100.0% | 0/4 | complete |
| swift/libswiftRegexBuilder | 97 | 97 | 0 | 100.0% | 0/97 | complete |
| swift/libswiftRemoteMirror | 49 | 0 | 49 | 0.0% | 0/49 | complete |
| swift/libswiftRuntime | 105 | 105 | 0 | 100.0% | 0/105 | complete |
| swift/libswiftSafariServices | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| swift/libswiftSceneKit | 27 | 0 | 27 | 0.0% | 0/27 | complete |
| swift/libswiftsimd | 1,359 | 1,359 | 0 | 100.0% | 0/1359 | complete |
| swift/libswiftSpatial | 1,149 | 0 | 1,149 | 0.0% | 0/1149 | complete |
| swift/libswiftSpeech | 503 | 0 | 503 | 0.0% | 0/503 | complete |
| swift/libswiftSpriteKit | 7 | 0 | 7 | 0.0% | 0/7 | complete |
| swift/libswiftSwiftOnoneSupport | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| swift/libswiftSynchronization | 33 | 33 | 0 | 100.0% | 0/33 | complete |
| swift/libswiftsys_time | 9 | 9 | 0 | 100.0% | 0/9 | complete |
| swift/libswiftSystem | 148 | 148 | 0 | 100.0% | 0/148 | complete |
| swift/libswiftSystem_Foundation | 13,974 | 13,082 | 892 | 93.6% | 0/13974 | complete |
| swift/libswiftUniformTypeIdentifiers | 190 | 190 | 0 | 100.0% | 0/190 | complete |
| swift/libswiftunistd | 4 | 4 | 0 | 100.0% | 0/4 | complete |
| swift/libswiftVideoToolbox | 108 | 108 | 0 | 100.0% | 0/108 | complete |
| swift/libswiftVision | 2,711 | 579 | 2,132 | 21.4% | 0/2711 | complete |
| swift/libswiftXPC | 211 | 211 | 0 | 100.0% | 0/211 | complete |
| SwiftData | 630 | 227 | 403 | 36.0% | 0/630 | complete |
| SwiftUI | 8,816 | 8,606 | 210 | 97.6% | 0/8816 | complete |
| SwiftUICore | 3,803 | 3,753 | 50 | 98.7% | 0/3803 | complete |
| Symbols | 276 | 272 | 4 | 98.6% | 0/276 | complete |
| SyncServices | 280 | 0 | 280 | 0.0% | 0/280 | complete |
| System | 7,267 | 6,568 | 699 | incomplete | 0/7267 | incomplete |
| SystemConfiguration | 467 | 467 | 0 | 100.0% | 300/467 | complete |
| SystemExtensions | 42 | 0 | 42 | 0.0% | 0/42 | complete |
| TabularData | 815 | 0 | 815 | 0.0% | 0/815 | complete |
| Tcl | 587 | 0 | 587 | 0.0% | 0/587 | complete |
| TelephonyMessagingKit | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| ThreadNetwork | 23 | 0 | 23 | 0.0% | 0/23 | complete |
| TipKit | 311 | 293 | 18 | 94.2% | 0/311 | complete |
| Tk | 0 | 0 | 0 | incomplete | 0/0 | incomplete |
| Translation | 85 | 0 | 85 | 0.0% | 0/85 | complete |
| TWAIN | 1 | 0 | 1 | 0.0% | 0/1 | complete |
| UniformTypeIdentifiers | 180 | 180 | 0 | 100.0% | 142/180 | complete |
| updaters/libAce3Updater | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| updaters/libAppleTconUARPUpdater | 12 | 0 | 12 | 0.0% | 0/12 | complete |
| updaters/libAppleTCONUpdater | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| updaters/libAppleTypeCRetimerUpdater | 10 | 0 | 10 | 0.0% | 0/10 | complete |
| updaters/libCentauriUpdater | 4 | 0 | 4 | 0.0% | 0/4 | complete |
| updaters/libPFXUpdater | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| updaters/libPS190Updater | 3 | 0 | 3 | 0.0% | 0/3 | complete |
| updaters/libSEUpdater | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| updaters/libT200Updater | 98 | 0 | 98 | 0.0% | 0/98 | complete |
| usd/libAlembic | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libHalf | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libIex | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libImath | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libOSD | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libtbb | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| usd/libusd_ms | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| UserNotifications | 162 | 139 | 23 | 85.8% | 7/162 | complete |
| UserNotificationsUI | 13 | 0 | 13 | 0.0% | 0/13 | complete |
| vecLib | 12,956 | 12,556 | 400 | 96.9% | 0/12956 | complete |
| VideoDecodeAcceleration | 8 | 0 | 8 | 0.0% | 0/8 | complete |
| VideoSubscriberAccount | 216 | 0 | 216 | 0.0% | 0/216 | complete |
| VideoToolbox | 578 | 576 | 2 | 99.7% | 323/578 | complete |
| Virtualization | 397 | 0 | 397 | 0.0% | 0/397 | complete |
| Vision | 2,711 | 579 | 2,132 | 21.4% | 51/2711 | complete |
| VisionKit | 116 | 0 | 116 | 0.0% | 0/116 | complete |
| vmnet | 55 | 0 | 55 | 0.0% | 0/55 | complete |
| WeatherKit | 623 | 0 | 623 | 0.0% | 0/623 | complete |
| WebKit | 2,952 | 871 | 2,081 | incomplete | 0/2952 | incomplete |
| WebKit/WebKitLegacy | 271 | 271 | 0 | 100.0% | 0/271 | complete |
| WidgetKit | 272 | 85 | 187 | 31.2% | 0/272 | complete |
| WiFiAware | 0 | 0 | 0 | 0.0% | 0/0 | empty |
| WorkoutKit | 240 | 0 | 240 | 0.0% | 0/240 | complete |

## Finch images not built

These SDK frameworks or dylibs have no Finch image. The size column is the number of API items found for that image.

| Framework or dylib | API items missing |
|---|---:|
| Matter | 18,058 |
| GameKit | 4,970 |
| RealityKit | 4,501 |
| RealityFoundation | 4,295 |
| CoreHID | 3,214 |
| MetalPerformanceShaders | 2,675 |
| swift/libswiftAccelerate | 2,357 |
| CreateMLComponents | 2,258 |
| HealthKit | 1,818 |
| swift/libswiftHealthKit | 1,818 |
| CreateML | 1,798 |
| libcoreroutine | 1,631 |
| MetalPerformanceShaders/MPSNeuralNetwork | 1,541 |
| BackgroundAssets | 1,439 |
| MusicKit | 1,370 |
| SceneKit | 1,271 |
| DiscRecording | 1,267 |
| swift/libswiftSpatial | 1,149 |
| libcorecrypto_trace | 1,092 |
| libcorecrypto_noasm | 1,073 |
| libnetsnmp | 1,013 |
| libnetsnmp.25 | 1,013 |
| AddressBook | 975 |
| libruby | 948 |
| libruby.2.6 | 948 |
| Ruby | 948 |
| MapKit | 845 |
| Charts | 840 |
| TabularData | 815 |
| libnetsnmpmibs | 806 |
| libnetsnmpmibs.25 | 806 |
| libauthinstall | 753 |
| Quartz/QuartzComposer | 747 |
| ModelIO | 688 |
| libxpc | 673 |
| MetalPerformanceShadersGraph | 653 |
| Photos | 630 |
| swift/libswiftPhotos | 630 |
| libnetsnmpagent | 629 |
| libnetsnmpagent.25 | 629 |
| AudioVideoBridging | 627 |
| WeatherKit | 623 |
| libramrod | 598 |
| libodmodule | 590 |
| Tcl | 587 |
| MLCompute | 573 |
| libapr-1 | 510 |
| libapr-1.0 | 510 |
| Speech | 503 |
| swift/libswiftSpeech | 503 |
| CoreDisplay | 495 |
| libamsupport | 493 |
| PassKit | 490 |
| GameplayKit | 448 |
| libboringssl | 447 |
| FoundationModels | 442 |
| libarchive | 425 |
| libarchive.2 | 425 |
| Kerberos | 418 |
| Virtualization | 397 |
| FileProvider | 391 |
| swift/libswiftFileProvider | 391 |
| PHASE | 363 |
| EventKit | 347 |
| MetalPerformanceShaders/MPSNDArray | 340 |
| BrowserEngineKit | 334 |
| introspection/libdispatch | 321 |
| CoreMIDIServer | 319 |
| FSKit | 312 |
| ImmersiveMediaSupport | 310 |
| swift/libswiftAppleArchive | 300 |
| libaxis | 298 |
| libtidy | 297 |
| libtidy.A | 297 |
| PencilKit | 297 |
| libFDR | 293 |
| libFDR_osx | 293 |
| libaprutil-1 | 292 |
| libaprutil-1.0 | 292 |
| InputMethodKit | 289 |
| libmecabra | 281 |
| SyncServices | 280 |
| Cinematic | 279 |
| PhotosUI | 275 |
| swift/libswiftPhotosUI | 275 |
| NaturalLanguage | 265 |
| CoreTelephony | 264 |
| MetalPerformanceShaders/MPSImage | 256 |
| MetalPerformanceShaders/MPSCore | 255 |
| WorkoutKit | 240 |
| LightweightCodeRequirements | 238 |
| MetalFX | 234 |
| CoreMotion | 232 |
| libAppleArchive | 232 |
| libNFC_Comet | 231 |
| libcmark-gfm | 223 |
| iTunesLibrary | 221 |
| libmdns | 218 |
| DockKit | 217 |
| VideoSubscriberAccount | 216 |
| libtailspin | 214 |
| libxar | 205 |
| libxar.1 | 205 |
| MediaExtension | 205 |
| MetricKit | 205 |
| IOUSBHost | 204 |
| libpcap | 200 |
| libpcap.A | 200 |
| GroupActivities | 196 |
| libhwtrace | 193 |
| ClassKit | 188 |
| Automator | 187 |
| MediaLibrary | 187 |
| ShazamKit | 185 |
| GLKit | 183 |
| libapple_nghttp2 | 182 |
| DriverKit | 161 |
| libcryptex | 161 |
| PaperKit | 160 |
| libiodbc | 154 |
| libiodbc.2 | 154 |
| libiodbc.2.1.18 | 154 |
| libmis | 154 |
| SharedWithYou | 154 |
| introspection/libsystem_pthread | 152 |
| libCRFSuite | 152 |
| libCRFSuite0.12 | 152 |
| ExtensionKit | 151 |
| swift/libswiftExtensionKit | 151 |
| libcryptex_core | 147 |
| libcoretls | 143 |
| OpenCL | 142 |
| libSMC | 139 |
| MatterSupport | 138 |
| MetalPerformanceShaders/MPSRayIntersector | 136 |
| libNFC_HAL | 135 |
| MailKit | 135 |
| CalendarStore | 129 |
| GLUT | 127 |
| libIOAccessoryManager | 127 |
| libheimdal-asn1 | 124 |
| libnfshared | 121 |
| ApplicationServices/ColorSyncLegacy | 120 |
| ApplicationServices/SpeechSynthesis | 119 |
| libmorphun | 118 |
| VisionKit | 116 |
| libPN548_API | 115 |
| CompositorServices | 114 |
| DVDPlayback | 114 |
| swift/libswiftExtensionFoundation | 111 |
| PermissionKit | 109 |
| ReplayKit | 108 |
| MetalPerformanceShaders/MPSMatrix | 106 |
| ImagePlayground | 105 |
| libbootpolicy | 105 |
| CarKey | 102 |
| CallKit | 101 |
| InstantMessage | 101 |
| SoundAnalysis | 101 |
| libdns_services | 99 |
| OpenAL | 98 |
| updaters/libT200Updater | 98 |
| libnetworkextension | 97 |
| AppleScriptKit | 96 |
| DirectoryService | 96 |
| libcurl | 93 |
| libcurl.3 | 93 |
| libcurl.4 | 93 |
| libdtrace | 93 |
| ManagedAppDistribution | 93 |
| Hypervisor | 89 |
| Translation | 85 |
| liblaunch | 83 |
| libmecab | 82 |
| DiscRecordingUI | 81 |
| JavaRuntimeSupport | 81 |
| libform | 81 |
| libform.5.4 | 81 |
| CoreServices/SearchKit | 79 |
| Social | 78 |
| libimage4 | 77 |
| libimg4 | 77 |
| NearbyInteraction | 76 |
| swift/libswiftNearbyInteraction | 76 |
| libcsfde | 75 |
| libParallelCompression | 75 |
| swift/libswiftARKit | 75 |
| MultipeerConnectivity | 74 |
| libpcre2-8 | 73 |
| libpcre2-8.0 | 73 |
| libTelephonyUtilDynamic | 73 |
| libAudioStatistics | 71 |
| libexpat | 71 |
| libexpat.1 | 71 |
| SharedWithYouCore | 71 |
| swift/libswiftMLCompute | 70 |
| libCoreStorage | 68 |
| libcryptex_interface | 68 |
| libsystemstats | 67 |
| libsasl2 | 66 |
| libsasl2.2 | 66 |
| libsasl2.2.0.1 | 66 |
| libsasl2.2.0.15 | 66 |
| libsasl2.2.0.21 | 66 |
| libsasl2.2.0.22 | 66 |
| libAppleEXR | 65 |
| libmenu | 64 |
| libmenu.5.4 | 64 |
| ParavirtualizedGraphics | 64 |
| libCoreEntitlements | 62 |
| libEndpointSecurity | 62 |
| libIOReport | 62 |
| PCSC | 62 |
| InstallerPlugins | 59 |
| libAccountPolicyTranslation | 58 |
| libFDRDecode | 58 |
| IdentityDocumentServices | 56 |
| libXplugin | 56 |
| libXplugin.1 | 56 |
| libeasyperf | 55 |
| libmrc | 55 |
| libperfcheck | 55 |
| vmnet | 55 |
| CoreAudioKit | 54 |
| libFosl_dynamic | 54 |
| libCoreEntitlements_V2 | 53 |
| libiodbcinst | 52 |
| libiodbcinst.2 | 52 |
| libiodbcinst.2.1.18 | 52 |
| GameSave | 51 |
| swift/libswiftModelIO | 51 |
| DeclaredAgeRange | 50 |
| PreferencePanes | 50 |
| swift/libswiftRemoteMirror | 49 |
| Collaboration | 48 |
| ExternalAccessory | 48 |
| AutomaticAssessmentConfiguration | 47 |
| AVRouting | 47 |
| DeviceDiscoveryExtension | 46 |
| OSLog | 46 |
| FinanceKit | 45 |
| Carbon/CommonPanels | 43 |
| Carbon/SpeechRecognition | 42 |
| SystemExtensions | 42 |
| IdentityLookup | 41 |
| libnetsnmptrapd | 40 |
| libnetsnmptrapd.25 | 40 |
| log/liblog_mdns | 40 |
| libAudioIssueDetector | 39 |
| libcodedirectory | 39 |
| libffi | 39 |
| NotificationCenter | 38 |
| log/liblog_mdnsresponder | 37 |
| log/liblog_srp | 37 |
| ScriptingBridge | 37 |
| libodaccesstoken | 36 |
| ScreenSaver | 35 |
| libipconfig | 33 |
| libpartition2_dynamic | 33 |
| IntentsUI | 32 |
| libchannel | 32 |
| libcmph | 32 |
| SafetyKit | 32 |
| libhunspell-1.2 | 31 |
| libhunspell-1.2.0 | 31 |
| libhunspell-1.2.0.0.0 | 31 |
| libpcre | 31 |
| libpcre.0 | 31 |
| LatentSemanticMapping | 30 |
| MediaToolbox | 30 |
| libAudioToolboxUtility | 29 |
| MetalPerformanceShaders/MPSHost | 28 |
| SensitiveContentAnalysis | 28 |
| ScreenTime | 27 |
| swift/libswiftSceneKit | 27 |
| Carbon/SecurityHI | 26 |
| LocalAuthentication/DaemonUtils | 26 |
| swift/libswiftPassKit | 26 |
| FinderSync | 25 |
| libTelephonyIOKitDynamic | 25 |
| swift/libswiftNaturalLanguage | 25 |
| GeoToolbox | 24 |
| libspindump | 24 |
| libnetquality | 23 |
| ThreadNetwork | 23 |
| Carbon/Ink | 22 |
| libapp_launch_measurement | 22 |
| LocalAuthentication/SharedUtils | 22 |
| libMemoryResourceException | 21 |
| libsysdiagnose | 21 |
| LocalAuthentication/MechanismBase | 21 |
| PushKit | 21 |
| ClassKitUI | 20 |
| libate | 19 |
| libauditd | 18 |
| libauditd.0 | 18 |
| libDHCPServer | 18 |
| libDHCPServer.A | 18 |
| libnfrestore | 18 |
| log/liblog_coreacc | 17 |
| libAppleSSE | 16 |
| libIASAuthReboot | 15 |
| libpanel | 15 |
| libpanel.5.4 | 15 |
| libSoftwareUpdateSSO | 15 |
| AppleConvergedTransport | 14 |
| DeviceCheck | 14 |
| ExceptionHandling | 14 |
| FamilyControls | 14 |
| libdpfu | 14 |
| libKernelCollectionBuilder | 14 |
| liblangid | 14 |
| StickerKit | 14 |
| FileProviderUI | 13 |
| libkxld | 13 |
| libMatch | 13 |
| libMatch.1 | 13 |
| SecurityUI | 13 |
| UserNotificationsUI | 13 |
| libcupsimage | 12 |
| libcupsimage.2 | 12 |
| libfakelink | 12 |
| libhvf | 12 |
| libxcselect | 12 |
| SensorKit | 12 |
| updaters/libAppleTconUARPUpdater | 12 |
| ActivityKit | 11 |
| FinanceKitUI | 11 |
| IdentityDocumentServicesUI | 11 |
| libBSDPClient | 11 |
| libBSDPClient.A | 11 |
| swift/libswiftCoreMediaIO | 11 |
| DeviceActivity | 10 |
| libcupolicy | 10 |
| libdscsym | 10 |
| libprequelite | 10 |
| updaters/libAppleTypeCRetimerUpdater | 10 |
| BusinessChat | 9 |
| libCTGreenTeaLogger | 9 |
| libIOGTrace | 9 |
| libquit | 9 |
| libUSBCfwflasher | 9 |
| libXARSigner | 9 |
| LocalAuthentication/ModuleBase | 9 |
| swift/libswiftMapKit | 9 |
| ExecutionPolicy | 8 |
| libChineseTokenizer | 8 |
| libenergytrace | 8 |
| libInterpreterSecurity | 8 |
| libquic | 8 |
| updaters/libSEUpdater | 8 |
| VideoDecodeAcceleration | 8 |
| libBootCacheLib | 7 |
| librealtime_safety | 7 |
| libThaiTokenizer | 7 |
| MetalPerformanceShaders/MPSBenchmarkLoop | 7 |
| swift/libswiftGLKit | 7 |
| swift/libswiftSpriteKit | 7 |
| AppTrackingTransparency | 6 |
| Carbon/Help | 6 |
| libATCommandStudioDynamic | 6 |
| libAXSpeechManager | 6 |
| libcoretls_cfhelpers | 6 |
| libPPMDataModel | 6 |
| libReverseProxyDevice | 6 |
| log/liblog_location | 6 |
| swift/libswiftGameplayKit | 6 |
| libAXSafeCategoryBundle | 5 |
| libipsec | 5 |
| libipsec.A | 5 |
| libnwswifttls | 5 |
| NetFS | 5 |
| ssh-keychain | 5 |
| swift/libswiftDemangle | 5 |
| AdServices | 4 |
| AdSupport | 4 |
| KernelManagement | 4 |
| libAHTRestore | 4 |
| libcryptex_trampoline | 4 |
| libDiskUnlock | 4 |
| libodfde | 4 |
| libpcre2-posix | 4 |
| libpcre2-posix.3 | 4 |
| libpcreposix | 4 |
| libpcreposix.0 | 4 |
| libSCLM | 4 |
| libTLE | 4 |
| libusrtcp | 4 |
| libxpc_datastores | 4 |
| log/liblog_AppStoreDaemon | 4 |
| updaters/libCentauriUpdater | 4 |
| AutomaticAssessmentConfiguration/AACClient | 3 |
| BrowserEngineCore | 3 |
| libAppletTranslationLibrary | 3 |
| libBASupport | 3 |
| libInFieldCollection | 3 |
| libnfstorage | 3 |
| libSLAMDynamic | 3 |
| libTelephonyDebugDynamic | 3 |
| updaters/libAce3Updater | 3 |
| updaters/libAppleTCONUpdater | 3 |
| updaters/libPFXUpdater | 3 |
| updaters/libPS190Updater | 3 |
| AutomaticAssessmentConfiguration/AACDependencies | 2 |
| CoreServices/DictionaryServices | 2 |
| libheimdalasn1 | 2 |
| libIASUnifiedProgress | 2 |
| libPPM | 2 |
| libunc | 2 |
| log/liblog_geo | 2 |
| log/liblog_SystemConfiguration | 2 |
| Message | 2 |
| MetalPerformanceShaders/MPSFunctions | 2 |
| ProximityReaderStub | 2 |
| AppleScriptObjC | 1 |
| Kernel | 1 |
| libAmber | 1 |
| libCoreRepairState | 1 |
| libemptyRecovery | 1 |
| libffi-trampolines | 1 |
| libgermantok | 1 |
| libManagedConfigurationFiles | 1 |
| libnetsnmphelpers | 1 |
| libnetsnmphelpers.25 | 1 |
| libSecureMAHelper | 1 |
| libskit | 1 |
| libtzupdate | 1 |
| libUniversalAccess | 1 |
| log/liblog_network | 1 |
| log/liblog_odtypes | 1 |
| swift/libswiftOpenCL | 1 |
| swift/libswiftSafariServices | 1 |
| TWAIN | 1 |

## App impact

Priority score is missing API items multiplied by the number of apps app-sweep.py finds blocked by that framework.

| Framework or dylib | Missing API items | Apps blocked | Score |
|---|---:|---:|---:|
| AppKit | 2,363 | 15 | 35,445 |
| MetalPerformanceShaders | 2,675 | 8 | 21,400 |
| WebKit | 2,081 | 6 | 12,486 |
| MetalPerformanceShaders/MPSNeuralNetwork | 1,541 | 8 | 12,328 |
| RealityKit | 4,501 | 2 | 9,002 |
| ApplicationServices | 957 | 9 | 8,613 |
| RealityFoundation | 4,295 | 2 | 8,590 |
| MapKit | 845 | 10 | 8,450 |
| SceneKit | 1,271 | 6 | 7,626 |
| Quartz | 1,438 | 5 | 7,190 |
| Carbon | 1,222 | 5 | 6,110 |
| CoreServices | 487 | 11 | 5,357 |
| AVFoundation | 1,040 | 5 | 5,200 |
| StoreKit | 722 | 7 | 5,054 |
| Charts | 840 | 6 | 5,040 |
