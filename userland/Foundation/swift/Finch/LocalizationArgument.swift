// SPDX-License-Identifier: MIT OR Apache-2.0
// The arguments of a String.LocalizationValue. Each is kept as it was given, with its
// format style, so that it is formatted for the locale the string is asked for in, and so
// that a value can be archived. The cases' names are those of Apple's archives. A style
// those have no case for is formatted when it's archived.

internal import Foundation_Private

@available(macOS 12, iOS 15, tvOS 15, watchOS 8, *)
extension String.LocalizationValue {
    internal enum Argument: Sendable {
        case string(String)
        case int32(Int32)
        case uint32(UInt32)
        case int64(Int64)
        case uint64(UInt64)
        case float(Float)
        case double(Double)
        case cgfloat(CGFloat)
        case placeholder(Placeholder)
        case attributedString(AttributedString, options: AttributedString.InterpolationOptions)
        indirect case localizedStringResource(LocalizedStringResource)
        case formattedInt(Int, NumberFormat<IntegerFormatStyle<Int>, IntegerFormatStyle<Int>.Percent, IntegerFormatStyle<Int>.Currency>)
        case formattedFloat(Double, NumberFormat<FloatingPointFormatStyle<Double>, FloatingPointFormatStyle<Double>.Percent, FloatingPointFormatStyle<Double>.Currency>)
        case formattedDecimal(Decimal, NumberFormat<Decimal.FormatStyle, Decimal.FormatStyle.Percent, Decimal.FormatStyle.Currency>)
        case formattedDate(Date, DateFormat)
        case formattedDateInterval(Range<Date>, Date.IntervalFormatStyle)
        indirect case formattedList([LocalizedStringResource], ListFormatStyle<StringStyle, [String]>)
        case object(FinchObject)
        case formattedString(@Sendable (Locale) -> String)
        case formattedAttributedString(@Sendable (Locale) -> AttributedString)
    }

    /// An object, printed by the format.
    internal struct FinchObject: @unchecked Sendable { var object: NSObject }

    internal struct NumberFormat<Number: Codable & Hashable & Sendable, Percent: Codable & Hashable & Sendable,
                                 Currency: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
        enum Format: Codable, Hashable, Sendable {
            case number(Number)
            case percent(Percent)
            case currency(Currency)
        }
        var format: Format
        init(_ format: Format) { self.format = format }
    }

    internal struct DateFormat: Codable, Hashable, Sendable {
        enum Format: Codable, Hashable, Sendable {
            case dateTime(Date.FormatStyle)
            case verbatim(Date.VerbatimFormatStyle)
            case relative(Date.RelativeFormatStyle)
            case iso8601(Date.ISO8601FormatStyle)
        }
        var format: Format
        init(_ format: Format) { self.format = format }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension String.LocalizationValue.Argument {
    init?<T: _FormatSpecifiable>(_ value: T) {
        switch value._arg {
        case let v as Int32: self = .int32(v)
        case let v as UInt32: self = .uint32(v)
        case let v as Int64: self = .int64(v)
        case let v as UInt64: self = .uint64(v)
        case let v as Float: self = .float(v)
        case let v as CGFloat: self = .cgfloat(v)
        case let v as Double: self = .double(v)
        default: return nil
        }
    }

    init<T: Sendable, F: FormatStyle & Sendable>(_ value: T, format: F) where T == F.FormatInput, F.FormatOutput: StringProtocol {
        switch (value, format) {
        case let (v, f) as (Int, IntegerFormatStyle<Int>): self = .formattedInt(v, .init(.number(f)))
        case let (v, f) as (Int, IntegerFormatStyle<Int>.Percent): self = .formattedInt(v, .init(.percent(f)))
        case let (v, f) as (Int, IntegerFormatStyle<Int>.Currency): self = .formattedInt(v, .init(.currency(f)))
        case let (v, f) as (Double, FloatingPointFormatStyle<Double>): self = .formattedFloat(v, .init(.number(f)))
        case let (v, f) as (Double, FloatingPointFormatStyle<Double>.Percent): self = .formattedFloat(v, .init(.percent(f)))
        case let (v, f) as (Double, FloatingPointFormatStyle<Double>.Currency): self = .formattedFloat(v, .init(.currency(f)))
        case let (v, f) as (CGFloat, FloatingPointFormatStyle<CGFloat>):
            var style = FloatingPointFormatStyle<Double>(locale: f.locale)
            style.collection = f.collection
            self = .formattedFloat(Double(v), .init(.number(style)))
        case let (v, f) as (Decimal, Decimal.FormatStyle): self = .formattedDecimal(v, .init(.number(f)))
        case let (v, f) as (Decimal, Decimal.FormatStyle.Percent): self = .formattedDecimal(v, .init(.percent(f)))
        case let (v, f) as (Decimal, Decimal.FormatStyle.Currency): self = .formattedDecimal(v, .init(.currency(f)))
        case let (v, f) as (Date, Date.FormatStyle): self = .formattedDate(v, .init(.dateTime(f)))
        case let (v, f) as (Date, Date.VerbatimFormatStyle): self = .formattedDate(v, .init(.verbatim(f)))
        case let (v, f) as (Date, Date.RelativeFormatStyle): self = .formattedDate(v, .init(.relative(f)))
        case let (v, f) as (Date, Date.ISO8601FormatStyle): self = .formattedDate(v, .init(.iso8601(f)))
        case let (v, f) as (Range<Date>, Date.IntervalFormatStyle): self = .formattedDateInterval(v, f)
        default: self = .formattedString { String(format.locale($0).format(value)) }
        }
    }

    /// The value the format is given: `locale` is the one the whole string is formatted in.
    /// The next of `replacements` stands in for a placeholder.
    func formatArgument(locale: Locale, replacements: inout ArraySlice<any CVarArg>) -> any CVarArg {
        switch self {
        case .int32(let v): return v
        case .uint32(let v): return v
        case .int64(let v): return v
        case .uint64(let v): return v
        case .float(let v): return v
        case .double(let v): return v
        case .cgfloat(let v): return v
        case .object(let v): return v.object
        case .placeholder(let p):
            if let v = replacements.popFirst() { return v }
            switch p {
            case .int: return 0 as Int64
            case .uint: return 0 as UInt64
            case .float: return 0 as Float
            case .double: return 0 as Double
            case .object: return "(null)" as NSString
            }
        default: return text(locale: locale) as NSString
        }
    }

    private func text(locale: Locale) -> String {
        switch self {
        case .string(let s): return s
        case .attributedString(let a, _): return String(a.characters)
        case .localizedStringResource(var r):
            r.locale = locale
            return String(localized: r)
        case .formattedInt(let v, let f):
            switch f.format {
            case .number(let s): return s.locale(locale).format(v)
            case .percent(let s): return s.locale(locale).format(v)
            case .currency(let s): return s.locale(locale).format(v)
            }
        case .formattedFloat(let v, let f):
            switch f.format {
            case .number(let s): return s.locale(locale).format(v)
            case .percent(let s): return s.locale(locale).format(v)
            case .currency(let s): return s.locale(locale).format(v)
            }
        case .formattedDecimal(let v, let f):
            switch f.format {
            case .number(let s): return s.locale(locale).format(v)
            case .percent(let s): return s.locale(locale).format(v)
            case .currency(let s): return s.locale(locale).format(v)
            }
        case .formattedDate(let v, let f):
            switch f.format {
            case .dateTime(let s): return s.locale(locale).format(v)
            case .verbatim(let s): return s.locale(locale).format(v)
            case .relative(let s): return s.locale(locale).format(v)
            case .iso8601(let s): return s.format(v)
            }
        case .formattedDateInterval(let v, let s): return s.locale(locale).format(v)
        case .formattedList(let items, let s):
            return s.locale(locale).format(items.map { item in
                var item = item
                item.locale = locale
                return String(localized: item)
            })
        case .formattedString(let f): return f(locale)
        case .formattedAttributedString(let f): return String(f(locale).characters)
        case .object(let v): return v.object.description
        default: return ""   // (a number: formatArgument has it)
        }
    }

    /// The specifier a format has for this argument.
    fileprivate var specifier: String {
        switch self {
        case .int32: return "%d"
        case .uint32: return "%u"
        case .int64, .placeholder(.int): return "%lld"
        case .uint64, .placeholder(.uint): return "%llu"
        case .float, .placeholder(.float): return "%f"
        case .double, .cgfloat, .placeholder(.double): return "%lf"
        default: return "%@"
        }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension String.LocalizationValue.Argument: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.string(let x), .string(let y)): return x == y
        case (.int32(let x), .int32(let y)): return x == y
        case (.uint32(let x), .uint32(let y)): return x == y
        case (.int64(let x), .int64(let y)): return x == y
        case (.uint64(let x), .uint64(let y)): return x == y
        case (.float(let x), .float(let y)): return x == y
        case (.double(let x), .double(let y)): return x == y
        case (.cgfloat(let x), .cgfloat(let y)): return x == y
        case (.placeholder(let x), .placeholder(let y)): return x == y
        case (.attributedString(let x, let o), .attributedString(let y, let p)): return x == y && o == p
        case (.localizedStringResource(let x), .localizedStringResource(let y)): return x == y
        case (.formattedInt(let x, let f), .formattedInt(let y, let g)): return x == y && f == g
        case (.formattedFloat(let x, let f), .formattedFloat(let y, let g)): return x == y && f == g
        case (.formattedDecimal(let x, let f), .formattedDecimal(let y, let g)): return x == y && f == g
        case (.formattedDate(let x, let f), .formattedDate(let y, let g)): return x == y && f == g
        case (.formattedDateInterval(let x, let f), .formattedDateInterval(let y, let g)): return x == y && f == g
        case (.formattedList(let x, let f), .formattedList(let y, let g)): return x == y && f == g
        case (.object(let x), .object(let y)): return x.object.isEqual(y.object)
        // (other styles can't be compared: by what they print)
        case (.formattedString(let x), .formattedString(let y)): return x(.current) == y(.current)
        case (.formattedAttributedString(let x), .formattedAttributedString(let y)): return x(.current) == y(.current)
        default: return false
        }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension String.LocalizationValue.Argument: Codable {
    private enum Name: String, CodingKey {
        case string, int32, uint32, int64, uint64, float, double, cgfloat, placeholder, attributedString, localizedStringResource,
             formattedInt, formattedFloat, formattedDecimal, formattedDate, formattedDateInterval, formattedList
    }
    private enum Part: String, CodingKey { case _0, _1, options }

    func encode(to encoder: any Encoder) throws {
        var outer = encoder.container(keyedBy: Name.self)
        func write<A: Encodable>(_ name: Name, _ a: A) throws {
            var c = outer.nestedContainer(keyedBy: Part.self, forKey: name)
            try c.encode(a, forKey: ._0)
        }
        func write<A: Encodable, B: Encodable>(_ name: Name, _ a: A, _ b: B) throws {
            var c = outer.nestedContainer(keyedBy: Part.self, forKey: name)
            try c.encode(a, forKey: ._0)
            try c.encode(b, forKey: ._1)
        }
        func write(attributed a: AttributedString, _ options: AttributedString.InterpolationOptions) throws {
            var c = outer.nestedContainer(keyedBy: Part.self, forKey: .attributedString)
            try c.encode(a, forKey: ._0)
            try c.encode(options.rawValue, forKey: .options)
        }
        switch self {
        case .string(let v): try write(.string, v)
        case .int32(let v): try write(.int32, v)
        case .uint32(let v): try write(.uint32, v)
        case .int64(let v): try write(.int64, v)
        case .uint64(let v): try write(.uint64, v)
        case .float(let v): try write(.float, v)
        case .double(let v): try write(.double, v)
        case .cgfloat(let v): try write(.cgfloat, v)
        case .placeholder(let v): try write(.placeholder, v)
        case .attributedString(let v, let options): try write(attributed: v, options)
        case .localizedStringResource(let v): try write(.localizedStringResource, v)
        case .formattedInt(let v, let f): try write(.formattedInt, v, f)
        case .formattedFloat(let v, let f): try write(.formattedFloat, v, f)
        case .formattedDecimal(let v, let f): try write(.formattedDecimal, v, f)
        case .formattedDate(let v, let f): try write(.formattedDate, v, f)
        case .formattedDateInterval(let v, let f): try write(.formattedDateInterval, v, f)
        case .formattedList(let v, let f): try write(.formattedList, v, f)
        case .formattedAttributedString(let f): try write(attributed: f(.current), [])
        case .object, .formattedString: try write(.string, text(locale: .current))
        }
    }

    init(from decoder: any Decoder) throws {
        let outer = try decoder.container(keyedBy: Name.self)
        guard outer.allKeys.count == 1, let name = outer.allKeys.first else {
            throw DecodingError.typeMismatch(Self.self, .init(codingPath: decoder.codingPath,
                debugDescription: "Invalid number of keys found, expected one."))
        }
        let c = try outer.nestedContainer(keyedBy: Part.self, forKey: name)
        func read<A: Decodable>() throws -> A { try c.decode(A.self, forKey: ._0) }
        func format<B: Decodable>() throws -> B { try c.decode(B.self, forKey: ._1) }
        switch name {
        case .string: self = .string(try read())
        case .int32: self = .int32(try read())
        case .uint32: self = .uint32(try read())
        case .int64: self = .int64(try read())
        case .uint64: self = .uint64(try read())
        case .float: self = .float(try read())
        case .double: self = .double(try read())
        case .cgfloat: self = .cgfloat(try read())
        case .placeholder: self = .placeholder(try read())
        case .attributedString: self = .attributedString(try read(), options: .init(rawValue: try c.decode(UInt.self, forKey: .options)))
        case .localizedStringResource: self = .localizedStringResource(try read())
        case .formattedInt: self = .formattedInt(try read(), try format())
        case .formattedFloat: self = .formattedFloat(try read(), try format())
        case .formattedDecimal: self = .formattedDecimal(try read(), try format())
        case .formattedDate: self = .formattedDate(try read(), try format())
        case .formattedDateInterval: self = .formattedDateInterval(try read(), try format())
        case .formattedList: self = .formattedList(try read(), try format())
        }
    }
}

@available(macOS 13, iOS 16, tvOS 16, watchOS 9, *)
extension String.LocalizationValue: Codable {
    private enum CodingKeys: String, CodingKey { case key, arguments }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(arguments, forKey: .arguments)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .key))
        arguments = try c.decode([Argument].self, forKey: .arguments)
        guard !arguments.isEmpty else { return }
        // An archive may come from elsewhere: its key must be a format for its arguments.
        var none: ArraySlice<any CVarArg> = []
        let specifiers = arguments.map(\.specifier).joined(separator: " ")
        let mismatch = withVaList(arguments.map { $0.formatArgument(locale: .current, replacements: &none) }) {
            _FinchFormatError(key, specifiers, $0)
        }
        if let mismatch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Format string does not match format arguments.", underlyingError: mismatch))
        }
    }
}
