// SPDX-License-Identifier: MIT OR Apache-2.0
// finch-swift-values-test: the smaller Swift additions of Foundation: units for a locale,
// measurements as byte counts, the coding and bridging of morphologies, range sets,
// dispatch data as a DataProtocol, secure decoding of collections, URL resources, request
// and resource values. For the diff between Apple's Foundation and Finch's.
import Foundation

func json<T: Encodable>(_ v: T) -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do { return String(decoding: try e.encode(v), as: UTF8.self) } catch { return "\(error)" }
}
func back<T: Codable & Equatable>(_ v: T) {
    print(json(v), terminator: " ")
    do { print(try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v)) == v) } catch { print(error) }
}
func read<T: Decodable>(_ t: T.Type, _ s: String) {
    do { print(t, s, try JSONDecoder().decode(T.self, from: Data(s.utf8))) }
    catch let e as DecodingError {
        switch e {
        case .dataCorrupted(let c): print(t, s, "corrupted:", c.debugDescription, c.codingPath)
        case .typeMismatch(_, let c): print(t, s, "mismatch:", c.debugDescription, c.codingPath)
        case .keyNotFound(let k, let c): print(t, s, "missing", k.stringValue, c.debugDescription)
        case .valueNotFound(_, let c): print(t, s, "no value:", c.debugDescription)
        @unknown default: print("?")
        }
    } catch { print(t, s, error) }
}

// Units.
for l in ["en_US", "en_GB", "de_DE", "fr_CA", "ja_JP", "en_US@measure=metric", "en_US@measure=uksystem", "zz", "und_US", "en_LR", "sv_SE"] {
    let l = Locale(identifier: l)
    func s(_ u: Unit) -> String { "\(u.symbol)" }
    print(l.identifier, "length", s(UnitLength(forLocale: l)), s(UnitLength(forLocale: l, usage: .general)), s(UnitLength(forLocale: l, usage: .person)),
          s(UnitLength(forLocale: l, usage: .personHeight)), s(UnitLength(forLocale: l, usage: .road)), s(UnitLength(forLocale: l, usage: .visibility)),
          s(UnitLength(forLocale: l, usage: .focalLength)), s(UnitLength(forLocale: l, usage: .rainfall)), s(UnitLength(forLocale: l, usage: .snowfall)),
          s(UnitLength(forLocale: l, usage: .asProvided)))
    print("  temperature", s(UnitTemperature(forLocale: l)), s(UnitTemperature(forLocale: l, usage: .weather)), s(UnitTemperature(forLocale: l, usage: .person)),
          "mass", s(UnitMass(forLocale: l)), s(UnitMass(forLocale: l, usage: .personWeight)),
          "energy", s(UnitEnergy(forLocale: l)), s(UnitEnergy(forLocale: l, usage: .food)), s(UnitEnergy(forLocale: l, usage: .workout)),
          "pressure", s(UnitPressure(forLocale: l)), s(UnitPressure(forLocale: l, usage: .barometric)),
          "speed", s(UnitSpeed(forLocale: l)), s(UnitSpeed(forLocale: l, usage: .wind)),
          "volume", s(UnitVolume(forLocale: l)), s(UnitVolume(forLocale: l, usage: .liquid)))
    print("  others", s(UnitArea(forLocale: l)), s(UnitDuration(forLocale: l)), s(UnitAngle(forLocale: l)), s(UnitPower(forLocale: l)), s(UnitFrequency(forLocale: l)),
          s(UnitInformationStorage(forLocale: l)), s(UnitFuelEfficiency(forLocale: l)), s(UnitAcceleration(forLocale: l)), s(UnitElectricCharge(forLocale: l)),
          s(UnitElectricCurrent(forLocale: l)), s(UnitElectricResistance(forLocale: l)), s(UnitElectricPotentialDifference(forLocale: l)),
          s(UnitConcentrationMass(forLocale: l)), s(UnitDispersion(forLocale: l)), s(UnitIlluminance(forLocale: l)))
}

// Byte counts.
/// The runs of an attributed string, the attributes in a fixed order.
func runs(_ a: AttributedString) -> String {
    a.runs.map { run in
        "[" + String(a[run.range].characters) + " " + "\(run.attributes)".split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count > 1 }.sorted().joined(separator: ", ") + "]"
    }.joined()
}
let us = Locale(identifier: "en_US")
typealias BC = Measurement<UnitInformationStorage>.FormatStyle.ByteCount
for m in [Measurement(value: 0, unit: UnitInformationStorage.bytes), .init(value: 1.5, unit: .megabytes), .init(value: 12, unit: .bits), .init(value: 3, unit: .gibibytes),
          .init(value: -2, unit: .kilobytes), .init(value: 0.3, unit: .bytes), .init(value: 1e30, unit: .bytes), .init(value: .nan, unit: .bytes), .init(value: -.infinity, unit: .bytes),
          .init(value: 999_999.7, unit: .bytes), .init(value: 9.2233720368547758e18, unit: .bytes)] {
    if !m.value.isFinite || m.value > 1e17 { continue }   // (Apple's traps)
    let s = BC(style: .file, allowedUnits: .all, spellsOutZero: true, includesActualByteCount: false, locale: us)
    let t = BC(style: .binary, allowedUnits: [.kb, .mb], spellsOutZero: false, includesActualByteCount: true, locale: Locale(identifier: "de_DE"))
    print(s.format(m), "|", t.format(m), "|", m.formatted(.byteCount(style: .memory).locale(us)), "|", runs(s.attributed.format(m)))
}
let bc = BC(style: .decimal, allowedUnits: .gb, spellsOutZero: true, includesActualByteCount: true, locale: us)
back(bc)
back(bc.attributed)
var ab = bc.attributed
ab.style = .memory; ab.allowedUnits = [.kb]; ab.spellsOutZero = false; ab.includesActualByteCount = false; ab.locale = Locale(identifier: "fr_FR")
print(ab == bc.attributed, ab.style, ab.allowedUnits, ab.spellsOutZero, ab.includesActualByteCount, ab.locale, ab.locale(us).locale)
back(ab)
print(bc == bc.locale(ab.locale), bc.hashValue == bc.locale(us).hashValue)
let defaults: BC = .byteCount(style: .file)
print(defaults.allowedUnits == .all, defaults.spellsOutZero, defaults.includesActualByteCount, defaults.locale == .autoupdatingCurrent, defaults.locale == .current)

// Morphology.
back(Morphology.GrammaticalGender.feminine); back(Morphology.GrammaticalGender.masculine); back(Morphology.GrammaticalGender.neuter)
for v in 1...14 { back(Morphology.PartOfSpeech(rawValue: v)!) }
for v in 1...6 { back(Morphology.GrammaticalNumber(rawValue: v)!) }
for v in 1...14 { back(Morphology.GrammaticalCase(rawValue: v)!) }
for v in 1...3 { back(Morphology.GrammaticalPerson(rawValue: v)!); back(Morphology.PronounType(rawValue: v)!) }
for v in 1...2 { back(Morphology.Determination(rawValue: v)!); back(Morphology.Definiteness(rawValue: v)!) }
read(Morphology.GrammaticalGender.self, "\"other\""); read(Morphology.GrammaticalGender.self, "1"); read(Morphology.GrammaticalGender.self, "9")
read(Morphology.PartOfSpeech.self, "\"x\""); read(Morphology.GrammaticalCase.self, "\"x\""); read(Morphology.PronounType.self, "7")
read(Morphology.GrammaticalNumber.self, "null")
var m = Morphology()
back(m)
m.grammaticalGender = .neuter; m.partOfSpeech = .verb; m.number = .plural; m.grammaticalCase = .dative; m.grammaticalPerson = .third
m.pronounType = .reflexive; m.determination = .dependent; m.definiteness = .definite
back(m); print(m.isUnspecified, Morphology().isUnspecified)
back(InflectionRule.automatic); back(InflectionRule.explicit(m)); back(InflectionRule(morphology: Morphology()))
read(InflectionRule.self, "{}"); read(InflectionRule.self, "\"automatic\""); read(InflectionRule.self, "true"); read(Morphology.self, "{\"number\":\"x\"}"); read(Morphology.self, "{\"number\":2,\"x\":3}")
let pronoun = Morphology.Pronoun(pronoun: "they", morphology: m, dependentMorphology: nil)
back(pronoun); back(Morphology.Pronoun(pronoun: "x", morphology: m, dependentMorphology: Morphology()))
m.grammaticalPerson = nil   // (Apple's loses it on the way to Objective-C)
let bridged = Morphology.Pronoun(pronoun: "they", morphology: m, dependentMorphology: nil)
let nm = m as __NSMorphology
print(nm.grammaticalGender.rawValue, nm.partOfSpeech.rawValue, nm.number.rawValue, nm.grammaticalCase.rawValue, nm.grammaticalPerson.rawValue, nm.pronounType.rawValue,
      nm.determination.rawValue, nm.definiteness.rawValue, nm.isUnspecified, (nm as Morphology) == m)
let blank = __NSMorphology()
print(blank as Morphology == Morphology(), blank.isEqual(Morphology() as __NSMorphology), (blank as AnyObject as? Morphology) == Morphology(), nm as AnyObject is InflectionRule)
let rule = InflectionRule.explicit(m) as __NSInflectionRule
print(type(of: rule) is __NSInflectionRuleExplicit.Type, (rule as InflectionRule) == .explicit(m), InflectionRule.automatic as __NSInflectionRule === __NSInflectionRule.automatic,
      __NSInflectionRule.automatic as InflectionRule == .automatic)
let np = bridged as __NSMorphologyPronoun
print(np.pronoun, np.morphology.number.rawValue, np.dependentMorphology as Any, np as Morphology.Pronoun == bridged)
let term = TermOfAddress.localized(language: Locale.Language(identifier: "de"), pronouns: [bridged])
for t in [TermOfAddress.neutral, .feminine, .masculine, term] {
    let n = t as __NSTermOfAddress
    print(json(t), n.languageIdentifier as Any, n.pronouns?.count as Any, n as TermOfAddress == t)
    back(t)
}
print((nil as __NSTermOfAddress?) as TermOfAddress? as Any)

// Range sets.
let ranges = RangeSet([2..<5, 7..<8])
print(IndexSet(integersIn: ranges) as Any, IndexSet(integersIn: RangeSet<Int>()) as Any, IndexSet(integersIn: RangeSet([-3..<2])) as Any,
      RangeSet(IndexSet([1, 2, 3, 9])), RangeSet(IndexSet()))
print(IndexSet(integersIn: RangeSet([Int.max - 2..<Int.max])) as Any)

// Dispatch data.
var dd = DispatchData.empty
for part in [[1, 2, 3], [4], [5, 6]] as [[UInt8]] { part.withUnsafeBytes { dd.append(DispatchData(bytes: $0)) } }
print(dd.regions.count, dd.regions.map { "\($0.startIndex)..<\($0.endIndex) \(Array($0))" }, dd.regions.map { $0.regions.count })
print(dd.regions[1].first as Any, dd.regions[2][5], dd.regions[0].withUnsafeBytes { $0.count }, dd.firstRange(of: Data([4, 5])) as Any, DispatchData.empty.regions.count)
print(Data(dd) == Data([1, 2, 3, 4, 5, 6]), Array(dd.subdata(in: 2..<5).regions.map { Array($0) }), dd.regions[2].firstRange(of: [6]) as Any)
var out = [UInt8](repeating: 0, count: 6)
print(dd.copyBytes(to: UnsafeMutableRawBufferPointer(mutating: out.withUnsafeMutableBytes { UnsafeRawBufferPointer($0) }), from: 1..<4), out.prefix(3))

// Secure decoding.
func archive(_ v: Any) -> Data { try! NSKeyedArchiver.archivedData(withRootObject: v, requiringSecureCoding: false) }
func attempt<T>(_ what: String, _ f: () throws -> T) {
    do { print(what, String(describing: try f())) } catch { let e = error as NSError; print(what, e.domain, e.code, e.localizedDescription) }
}
let strings = archive(["a", "b"]), mixed = archive(["a", 1] as [Any]), table = archive(["k": 1, "l": 2]), url = archive([NSURL(string: "x:y")!])
attempt("array") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSString.self, from: strings) }
attempt("array wrong") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSNumber.self, from: strings) }
attempt("array not") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSString.self, from: table) }
attempt("array url") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSString.self, from: url) }
attempt("array junk") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: NSString.self, from: Data([1])) }
attempt("array mixed") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClasses: [NSString.self, NSNumber.self], from: mixed) }
attempt("array mixed wrong") { try NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClasses: [NSString.self], from: mixed) }
attempt("dictionary") { try NSKeyedUnarchiver.unarchivedDictionary(ofKeyClass: NSString.self, objectClass: NSNumber.self, from: table)?.map { "\($0.key)\($0.value)" }.sorted() as Any }
attempt("dictionary wrong") { try NSKeyedUnarchiver.unarchivedDictionary(ofKeyClass: NSString.self, objectClass: NSString.self, from: table) }
attempt("dictionary not") { try NSKeyedUnarchiver.unarchivedDictionary(ofKeyClass: NSString.self, objectClass: NSString.self, from: strings) }
attempt("dictionary any") { try NSKeyedUnarchiver.unarchivedDictionary(keysOfClasses: [NSString.self], objectsOfClasses: [NSNumber.self], from: table)?.map { "\($0.key)\($0.value)" }.sorted() as Any }
attempt("dictionary any wrong") { try NSKeyedUnarchiver.unarchivedDictionary(keysOfClasses: [NSNumber.self], objectsOfClasses: [NSNumber.self], from: table)?.map { "\($0.key)\($0.value)" }.sorted() as Any }
let ka = NSKeyedArchiver(requiringSecureCoding: true)
ka.encode(["a", "b"] as NSArray, forKey: "s"); ka.encode(["a", 1] as NSArray, forKey: "m"); ka.encode(["k": 1] as NSDictionary, forKey: "d"); ka.encode("x", forKey: "x"); ka.encode(5, forKey: "i")
for policy in [NSCoder.DecodingFailurePolicy.setErrorAndReturn] {
    for key in ["s", "m", "d", "i", "none"] {   // (a string where an array should be raises in Apple's)
        func with(_ what: String, _ f: (NSKeyedUnarchiver) -> Any?) {
            let u = try! NSKeyedUnarchiver(forReadingFrom: ka.encodedData)
            u.decodingFailurePolicy = policy
            let r = f(u)
            print(key, what, r ?? "nil", (u.error as NSError?).map { "\($0.domain) \($0.code)" } ?? "no error")
        }
        with("array") { $0.decodeArrayOfObjects(ofClass: NSString.self, forKey: key) }
        with("array of") { $0.decodeArrayOfObjects(ofClasses: [NSString.self, NSNumber.self], forKey: key) }
        with("dictionary") { $0.decodeDictionary(withKeyClass: NSString.self, objectClass: NSNumber.self, forKey: key) }
        with("dictionary of") { $0.decodeDictionary(withKeysOfClasses: [NSString.self], objectsOfClasses: [NSString.self], forKey: key) }
    }
}

// Files, requests, errors.
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("finch-swift-values-\(getpid())")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let file = dir.appendingPathComponent("f")
try! Data([1, 2, 3, 4]).write(to: file)
let h = try! FileHandle(forReadingFrom: file)
attempt("offset") { try h.offset() }
attempt("read") { try h.read(upToCount: 3)! as NSData }
attempt("offset") { try h.offset() }
try! h.close()   // (the error of a closed one is whatever errno was, in Apple's)
do { print("closed", try h.offset()) } catch { print("closed", (error as NSError).domain) }
attempt("pipe") { try Pipe().fileHandleForReading.offset() }
let values = try! file.resourceValues(forKeys: [.ubiquitousItemIsSyncPausedKey, .ubiquitousItemSupportedSyncControlsKey])
print(values.ubiquitousItemIsSyncPaused as Any, values.ubiquitousItemSupportedSyncControls as Any)
print(URLResourceValues().ubiquitousItemIsSyncPaused as Any)
var request = URLRequest(url: URL(string: "https://example.com")!)
print(request.allowsUltraConstrainedNetworkAccess, (request as NSURLRequest).allowsUltraConstrainedNetworkAccess)
let before = request
request.allowsUltraConstrainedNetworkAccess = true
print(request.allowsUltraConstrainedNetworkAccess, before.allowsUltraConstrainedNetworkAccess, request == before, request.hashValue == before.hashValue, (request as NSURLRequest).allowsUltraConstrainedNetworkAccess)
let resume = URLError(.cancelled, userInfo: [NSURLSessionUploadTaskResumeData: Data([1])])
print(resume.uploadTaskResumeData as Any, resume.downloadTaskResumeData as Any, URLError(.cancelled).uploadTaskResumeData as Any)

// URL resources.
let bundle = dir.appendingPathComponent("R.bundle")
for (p, s) in [("en.lproj/A.txt", "en"), ("fr.lproj/A.txt", "fr"), ("B.txt", "b"), ("sub/C.txt", "c"), ("fr.lproj/sub/D.txt", "d"), ("en.lproj/S.strings", "\"k\" = \"english\"; \"only\" = \"en\";"),
               ("fr.lproj/S.strings", "\"k\" = \"french\";"), ("fr.lproj/Localizable.strings", "\"k\" = \"french main\";")] {
    let u = bundle.appendingPathComponent("Contents/Resources/" + p)
    try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(s.utf8).write(to: u)
}
try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.finch.r", "CFBundleDevelopmentRegion": "en", "CFBundlePackageType": "BNDL"], format: .xml, options: 0)
    .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
let b = Bundle(url: bundle)!
func tidy(_ s: String) -> String { s.replacingOccurrences(of: dir.resolvingSymlinksInPath().path, with: "DIR").replacingOccurrences(of: dir.path, with: "DIR").replacingOccurrences(of: "/private", with: "") }
for (n, d) in [("A.txt", nil), ("A", nil), ("B.txt", nil), ("C.txt", "sub"), ("C.txt", nil), ("D.txt", "sub"), ("sub/C.txt", nil), ("", nil), ("none", nil)] as [(String, String?)] {
    for l in ["en", "fr", "de"] {
        let r = URLResource(name: n, subdirectory: d, locale: Locale(identifier: l), bundle: b)
        print(n, d ?? "-", l, URL(resource: r).map { tidy($0.relativeString) + " base " + tidy($0.baseURL?.absoluteString ?? "none") } ?? "nil")
    }
}
let r = URLResource(name: "A.txt", locale: us, bundle: b)
print(r.name, r.subdirectory as Any, r.locale, r.bundle === b, tidy(json(r)))
print(r == URLResource(name: "A.txt", locale: us, bundle: b), r == URLResource(name: "A.txt", bundle: b), r == URLResource(name: "A.txt", subdirectory: "", locale: us, bundle: b))
do { print(try JSONDecoder().decode(URLResource.self, from: JSONEncoder().encode(r)) == r) } catch { print("decode", type(of: error)) }
do { print(try JSONDecoder().decode(URLResource.self, from: JSONEncoder().encode(URLResource(name: "x", subdirectory: "y"))).bundle === Bundle.main) } catch { print("decode", type(of: error)) }
print(tidy(json(URLResource(name: "x", subdirectory: "y", locale: us))))
print(r.hashValue == URLResource(name: "A.txt", locale: us, bundle: b).hashValue)
for ls in [["fr"], ["en"], ["de"], ["fr", "en"], ["fr-CA"], []] {
    let ls = ls.map { Locale.Language(identifier: $0) }
    print(b.localizedString(forKey: "k", value: nil, table: "S", localizations: ls), b.localizedString(forKey: "only", value: "v", table: "S", localizations: ls),
          b.localizedString(forKey: "k", value: "v", table: nil, localizations: ls), b.localizedString(forKey: "none", value: nil, table: "None", localizations: ls), b.localizedString(forKey: "none", value: "", table: "S", localizations: ls))
}

// The names the codes had in Swift 2.
let oldNames: [Int] = [
    CocoaError.fileNoSuchFileError.rawValue, CocoaError.fileLockingError.rawValue, CocoaError.fileReadUnknownError.rawValue,
    CocoaError.fileReadNoPermissionError.rawValue, CocoaError.fileReadInvalidFileNameError.rawValue, CocoaError.fileReadCorruptFileError.rawValue,
    CocoaError.fileReadNoSuchFileError.rawValue, CocoaError.fileReadInapplicableStringEncodingError.rawValue,
    CocoaError.fileReadUnsupportedSchemeError.rawValue, CocoaError.fileReadTooLargeError.rawValue,
    CocoaError.fileReadUnknownStringEncodingError.rawValue, CocoaError.fileWriteUnknownError.rawValue, CocoaError.fileWriteNoPermissionError.rawValue,
    CocoaError.fileWriteInvalidFileNameError.rawValue, CocoaError.fileWriteFileExistsError.rawValue,
    CocoaError.fileWriteInapplicableStringEncodingError.rawValue, CocoaError.fileWriteUnsupportedSchemeError.rawValue,
    CocoaError.fileWriteOutOfSpaceError.rawValue, CocoaError.fileWriteVolumeReadOnlyError.rawValue,
    CocoaError.fileManagerUnmountUnknownError.rawValue, CocoaError.fileManagerUnmountBusyError.rawValue, CocoaError.keyValueValidationError.rawValue,
    CocoaError.formattingError.rawValue, CocoaError.userCancelledError.rawValue, CocoaError.featureUnsupportedError.rawValue,
    CocoaError.executableNotLoadableError.rawValue, CocoaError.executableArchitectureMismatchError.rawValue,
    CocoaError.executableRuntimeMismatchError.rawValue, CocoaError.executableLoadError.rawValue, CocoaError.executableLinkError.rawValue,
    CocoaError.propertyListReadCorruptError.rawValue, CocoaError.propertyListReadUnknownVersionError.rawValue,
    CocoaError.propertyListReadStreamError.rawValue, CocoaError.propertyListWriteStreamError.rawValue,
    CocoaError.propertyListWriteInvalidError.rawValue, CocoaError.ubiquitousFileUnavailableError.rawValue,
    CocoaError.ubiquitousFileNotUploadedDueToQuotaError.rawValue, CocoaError.userActivityHandoffFailedError.rawValue,
    CocoaError.userActivityConnectionUnavailableError.rawValue, CocoaError.userActivityRemoteApplicationTimedOutError.rawValue,
    CocoaError.userActivityHandoffUserInfoTooLargeError.rawValue, CocoaError.coderReadCorruptError.rawValue,
    CocoaError.coderValueNotFoundError.rawValue,
]
let oldCodes: [Int] = [
    CocoaError.Code.fileNoSuchFileError.rawValue, CocoaError.Code.fileLockingError.rawValue, CocoaError.Code.fileReadUnknownError.rawValue,
    CocoaError.Code.fileReadNoPermissionError.rawValue, CocoaError.Code.fileReadInvalidFileNameError.rawValue,
    CocoaError.Code.fileReadCorruptFileError.rawValue, CocoaError.Code.fileReadNoSuchFileError.rawValue,
    CocoaError.Code.fileReadInapplicableStringEncodingError.rawValue, CocoaError.Code.fileReadUnsupportedSchemeError.rawValue,
    CocoaError.Code.fileReadTooLargeError.rawValue, CocoaError.Code.fileReadUnknownStringEncodingError.rawValue,
    CocoaError.Code.fileWriteUnknownError.rawValue, CocoaError.Code.fileWriteNoPermissionError.rawValue,
    CocoaError.Code.fileWriteInvalidFileNameError.rawValue, CocoaError.Code.fileWriteFileExistsError.rawValue,
    CocoaError.Code.fileWriteInapplicableStringEncodingError.rawValue, CocoaError.Code.fileWriteUnsupportedSchemeError.rawValue,
    CocoaError.Code.fileWriteOutOfSpaceError.rawValue, CocoaError.Code.fileWriteVolumeReadOnlyError.rawValue,
    CocoaError.Code.fileManagerUnmountUnknownError.rawValue, CocoaError.Code.fileManagerUnmountBusyError.rawValue,
    CocoaError.Code.keyValueValidationError.rawValue, CocoaError.Code.formattingError.rawValue, CocoaError.Code.userCancelledError.rawValue,
    CocoaError.Code.featureUnsupportedError.rawValue, CocoaError.Code.executableNotLoadableError.rawValue,
    CocoaError.Code.executableArchitectureMismatchError.rawValue, CocoaError.Code.executableRuntimeMismatchError.rawValue,
    CocoaError.Code.executableLoadError.rawValue, CocoaError.Code.executableLinkError.rawValue, CocoaError.Code.propertyListReadCorruptError.rawValue,
    CocoaError.Code.propertyListReadUnknownVersionError.rawValue, CocoaError.Code.propertyListReadStreamError.rawValue,
    CocoaError.Code.propertyListWriteStreamError.rawValue, CocoaError.Code.propertyListWriteInvalidError.rawValue,
    CocoaError.Code.ubiquitousFileUnavailableError.rawValue, CocoaError.Code.ubiquitousFileNotUploadedDueToQuotaError.rawValue,
    CocoaError.Code.userActivityHandoffFailedError.rawValue, CocoaError.Code.userActivityConnectionUnavailableError.rawValue,
    CocoaError.Code.userActivityRemoteApplicationTimedOutError.rawValue, CocoaError.Code.userActivityHandoffUserInfoTooLargeError.rawValue,
    CocoaError.Code.coderReadCorruptError.rawValue, CocoaError.Code.coderValueNotFoundError.rawValue,
]
print(oldNames, oldNames == oldCodes)

try! FileManager.default.removeItem(at: dir)
