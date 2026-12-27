#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Write AppIntents' declaration families as Swift source, at build time.

Two kinds of family have hundreds of members that only differ in types or in number:

- the typed initializers of IntentParameter and EntityProperty (one set for each type a value
  can have, with and without a title, resolvers, an options provider), the units a measurement
  parameter can be in, and the assistant schemas' names. Their signatures are read from the
  SDK's module interface on the building Mac, so that they are exactly the baseline's; each
  body is Finch's, and hands what it was given to the one stored form in Parameters.swift.
- the result builders' and dependencies' overloads by number of arguments, which are counted
  out here.

    userland/AppIntents/gen-declarations.py AppIntents.swiftinterface > Generated.swift
"""
import re
import sys

MAX = 15  # the most components a builder takes

# What an initializer's arguments are kept as (ParameterDetails' fields)
DETAILS = ['description', 'requestValueDialog', 'requestDisambiguationDialog', 'inputConnectionBehavior',
           'resolvers', 'optionsProvider', 'query', 'supportedValues', 'inputOptions', 'displayName', 'kind',
           'controlStyle', 'inclusiveRange', 'size', 'mode', 'currencyCodes', 'supportedContentTypes',
           'supportedTypeIdentifiers', 'displayStyle', 'unit', 'defaultUnit', 'unitAdjustForLocale',
           'supportsNegativeNumbers']


def blocks(lines):
    """The interface's top-level declarations: (attributes, lines)."""
    attributes, current, depth = [], [], 0
    for line in lines:
        if not current and (line.startswith('#') or not line.strip()):
            continue
        if not current and line.startswith('@') and not re.search(r'\b(struct|class|enum|protocol|macro|func|extension)\b', line):
            attributes.append(line)
            continue
        current.append(line)
        depth += line.count('{') - line.count('}')
        if depth == 0:
            yield attributes, current
            attributes, current = [], []


def split(text):
    """Split a parameter list at its top-level commas."""
    parts, depth, part, previous = [], 0, '', ''
    for c in text:
        if c in '(<[':
            depth += 1
        elif c in ')]' or (c == '>' and previous != '-'):
            depth -= 1
        if c == ',' and depth == 0:
            parts.append(part.strip())
            part = ''
        else:
            part += c
        previous = c
    if part.strip():
        parts.append(part.strip())
    return parts


def arguments(signature):
    """An initializer's (label, name, type) triples."""
    start = signature.index('(', signature.index('init'))
    if signature[signature.index('init') + 4] == '<':
        depth = 0
        for i in range(signature.index('<'), len(signature)):
            depth += {'<': 1, '>': -1}.get(signature[i], 0)
            if depth == 0:
                start = signature.index('(', i)
                break
    depth = 0
    for i in range(start, len(signature)):
        depth += {'(': 1, ')': -1}.get(signature[i], 0)
        if depth == 0:
            end = i
            break
    result = []
    for part in split(signature[start + 1:end]):
        part = re.sub(r'^@AppIntents\.ResolverSpecificationBuilder<[^>]*> ', '', part)
        names, type_ = part.split(':', 1)
        names = names.split()
        result.append((names[0], names[-1], type_.strip()))
    return result


def parameter_body(signature):
    title, default, details = '""', 'nil', {}
    for label, name, type_ in arguments(signature):
        if label == 'title':
            title = 'title'
        elif name == 'defaultValue':
            if type_.startswith('_const Swift.Double?') and 'Measurement' in CONTEXT:
                unit = 'defaultUnit' if 'defaultUnit:' in signature else 'unit'
                optional = '?' if unit == 'defaultUnit' else ''
                default = 'Self.measured(defaultValue, %s%s.foundationUnit)' % (unit, optional)
            elif type_.startswith('['):
                default = 'Self.collected(defaultValue)'
            else:
                default = 'defaultValue'
        elif label == 'resolvers':
            details['resolvers'] = '{ resolvers() }'
        elif label == 'defaultUnitAdjustForLocale':
            details['unitAdjustForLocale'] = name
        else:
            if label not in DETAILS:
                sys.exit('gen-declarations: unknown parameter argument %s in %s' % (label, signature))
            details[label] = name
    given = ', '.join('%s: %s' % (d, details[d]) for d in DETAILS if d in details)
    return 'self.init(title: %s, defaultValue: %s, details: ParameterDetails(%s))' % (title, default, given)


def property_body(signature):
    given = []
    for label, name, type_ in arguments(signature):
        given.append({'title': 'title: title', 'identifier': 'identifier: identifier',
                      'indexingKey': 'indexingKey: indexingKey', 'customIndexingKey': 'customIndexingKey: customIndexingKey',
                      'getter': 'source: .getter(getter)', 'getSetter': 'source: .getSetter(getSetter)',
                      'asyncGetter': 'source: .deferred(asyncGetter)'}[label])
    order = ['identifier', 'title', 'indexingKey', 'customIndexingKey', 'source']
    given.sort(key=lambda g: order.index(g.split(':')[0]))
    return 'self.init(stored: PropertyDetails(%s))' % ', '.join(given)


CONTEXT = ''


def members(lines, body, context_owner):
    """The members of an extension, each given a body."""
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        text = line.strip()
        if text.startswith('#') or not text:
            i += 1
        elif text.startswith('@available') and not re.search(r'\binit\b|\bvar\b', text):
            out.append(line)
            i += 1
        elif re.search(r'\bpublic init\b', text):
            out.append('%s { %s }' % (line, body(text)))
            i += 1
        elif re.match(r'(final )?public var \w+: .* \{$', text):
            name, type_ = re.match(r'(?:final )?public var (\w+): (.*) \{$', text).groups()
            read = {'dateKind': 'kind', 'parameterMode': 'mode'}.get(name, name)
            out.append('%s details.%s as? %s }' % (line, read, type_.rstrip('?')))
            while lines[i].strip() != '}':
                i += 1
            i += 1
        elif re.match(r'public enum \w+ \{$', text):
            name = re.match(r'public enum (\w+)', text).group(1)
            cases = []
            depth = 0
            while True:
                depth += lines[i].count('{') - lines[i].count('}')
                m = re.match(r'\s*case (\S+)$', lines[i])
                if m:
                    cases.append(m.group(1))
                i += 1
                if depth == 0:
                    break
            out.append('  public enum %s: Hashable {' % name)
            out += ['    case %s' % c for c in cases]
            unit = re.search(r'Measurement<Foundation\.(\w+)>', CONTEXT)
            if unit:
                out.append('    var foundationUnit: Foundation.%s {' % unit.group(1))
                out.append('      switch self {')
                out += ['      case .%s: .%s' % (c, c) for c in cases]
                out += ['      }', '    }']
            out.append('  }')
        else:
            sys.exit('gen-declarations: a member of an unknown kind in %s: %s' % (CONTEXT, text))
    return out


def typed(interface, out):
    global CONTEXT
    for attributes, lines in blocks(interface):
        header = lines[0]
        m = re.match(r'extension AppIntents\.(IntentParameter|EntityProperty|IntentParameterContext) where Value\.(ValueType|UnwrappedType)', header)
        if m:
            body = property_body if m.group(1) == 'EntityProperty' else parameter_body
            if 'Codable' in header or ('IntentParameterContext' not in header and not any('init' in l or 'var' in l or 'enum' in l for l in lines)):
                continue
            CONTEXT = header
            out += attributes + [header] + members(lines[1:-1], body, m.group(1)) + ['}']
        elif re.match(r'extension AppIntents\.IntentParameter\.\w+ : Swift\.CaseIterable', header):
            out += attributes + [header.rstrip(' {') + ' {}']


def schemas(interface, out):
    """The assistant schemas' domains and their members, which only name a schema."""
    for attributes, lines in blocks(interface):
        header = lines[0]
        if not re.match(r'extension AppIntents\.AssistantSchemas?\b', header) or header == 'extension AppIntents.AssistantSchema {':
            continue
        out += attributes
        if len(lines) == 1 or (len(lines) == 2 and lines[1] == '}'):
            out.append(header.rstrip(' {') + ' {}')
            continue
        if any('_marker' in l for l in lines):
            out += lines
            continue
        out.append(header)
        pending = []
        for i, line in enumerate(lines[1:-1], 1):
            m = re.match(r'(\s*.*public (?:static )?var \w+: some \S+) \{', line)
            if m:
                end = next(j for j in range(i, len(lines)) if lines[j] == '  }')
                schema = re.search(r'AssistantSchema\.(\w+)\("([^"]*)"\)', '\n'.join(lines[i:end]))
                if schema:
                    kind, name = schema.groups()
                else:  # not inlined: a domain, which is named as its property is
                    name = re.search(r'var (\w+):', line).group(1)
                    kind = re.search(r'(Intent|Entity|Enum)$', m.group(1)).group(1) + 'Schema'
                out += pending
                out.append('%s { AssistantSchema.%s("%s") }' % (m.group(1), kind, name))
                pending = []
            elif line.startswith('  @available'):
                pending.append(line)
        out.append('}')


def commas(f, n):
    return ', '.join(f(i) for i in range(n))


def units(interface, out):
    """Every unit a dimension's parameters know, for reading a measurement from text."""
    dimensions = {}
    for attributes, lines in blocks(interface):
        m = re.match(r'extension AppIntents\.IntentParameter where Value\.ValueType == Foundation\.Measurement<Foundation\.(\w+)>', lines[0])
        if m:
            cases = re.findall(r'\n    case (\w+)', '\n'.join(lines))
            if cases:
                dimensions.setdefault(m.group(1), cases)
    out.append('func parameterUnits(of dimension: Foundation.Unit.Type) -> [Foundation.Dimension] {')
    for name, cases in dimensions.items():
        out.append('  if dimension == Foundation.%s.self { return [%s] }' % (name, ', '.join('Foundation.%s.%s' % (name, c) for c in cases)))
    out += ['  return []', '}']


def counted(out):
    for n in range(1, MAX + 1):
        out.append('''extension IntentParameterDependency {
  convenience public init<%s>(%s) where %s {
    self.init(parameters: [%s])
  }
}''' % (commas(lambda i: f'V{i}, P{i}', n), commas(lambda i: f'_ k{i}: Swift.KeyPath<Intent, P{i}>', n),
            commas(lambda i: f'V{i} : _IntentValue, V{i} : Swift.Sendable, P{i} : IntentParameter<V{i}>', n),
            commas(lambda i: f'.init(k{i})', n)))
        tuple_ = 'Swift.KeyPath<Intent, P0>' if n == 1 else '(%s)' % commas(lambda i: f'K{i}', n)
        keys = '' if n == 1 else ', ' + commas(lambda i: f'K{i}', n)
        where = commas(lambda i: f'V{i} : _IntentValue, V{i} : Swift.Sendable', n) + ', ' + commas(lambda i: f'P{i} : IntentParameter<V{i}>', n)
        if n > 1:
            where += ', ' + commas(lambda i: f'K{i} : Swift.KeyPath<Intent, P{i}>', n)
        paths = 'parameters' if n == 1 else commas(lambda i: f'parameters.{i}', n)
        out.append('''extension IntentPrediction {
  public init<%s, %s%s>(parameters: T, displayRepresentation: @escaping (%s) -> DisplayRepresentation) where T == %s, %s {
    self.init(keyPaths: [%s]) { intent in
      displayRepresentation(%s)
    }
  }
}''' % (commas(lambda i: f'V{i}', n), commas(lambda i: f'P{i}', n), keys, commas(lambda i: f'_ value{i}: V{i}', n), tuple_, where, paths,
            commas(lambda i: 'intent[keyPath: %s].wrappedValue' % ('parameters' if n == 1 else f'parameters.{i}'), n)))
        if n > 1:
            out.append('''extension IntentPredictionsBuilder {
  public static func buildBlock<%s>(%s) -> TupleIntentPrediction<A0.Intent, (%s)> where Intent == A0.Intent, %s, %s {
    TupleIntentPrediction((%s))
  }
}''' % (commas(lambda i: f'A{i}', n), commas(lambda i: f'_ a{i}: A{i}', n), commas(lambda i: f'A{i}', n),
                commas(lambda i: f'A{i} : IntentPredictionConfiguration', n), commas(lambda i: f'A{i}.Intent == A{i + 1}.Intent', n - 1),
                commas(lambda i: f'a{i}', n)))
        same = '' if n == 1 else ', ' + commas(lambda i: f'C{i}.Intent == C{i + 1}.Intent', n - 1)
        out.append('''extension ParameterSummaryCaseBuilder {
  public static func buildBlock<%s, DefaultSummary>(%s, _ default: ParameterSummaryDefaultCaseCondition<Intent, Value, DefaultSummary>) -> ParameterSummaryTupleCaseCondition<Intent, Value, (%s, ParameterSummaryDefaultCaseCondition<Intent, Value, DefaultSummary>)> where Intent == C0.Intent, %s, DefaultSummary : ParameterSummary%s {
    ParameterSummaryTupleCaseCondition((%s, `default`))
  }
}''' % (commas(lambda i: f'C{i}', n), commas(lambda i: f'_ c{i}: C{i}', n), commas(lambda i: f'C{i}', n),
            commas(lambda i: f'C{i} : _ParameterSummarySwitchCase', n), same, commas(lambda i: f'c{i}', n)))
        out.append('''extension AppShortcutOptionsCollectionSpecificationBuilder {
  public static func buildBlock<%s>(%s) -> some AppShortcutOptionsCollectionSpecification<Value> where %s {
    AppShortcutOptionsCollectionList<Value>([%s])
  }
}''' % (commas(lambda i: f'C{i}', n), commas(lambda i: f'_ c{i}: C{i}', n),
            commas(lambda i: f'C{i} : AppShortcutOptionsCollectionProtocol', n), commas(lambda i: f'c{i}', n)))
        if n > 1:
            out.append('''extension ResolverSpecificationBuilder {
  public static func buildBlock<%s>(%s) -> some ResolverSpecification where %s {
    ResolverList<R0.Output>([%s])
  }
}''' % (commas(lambda i: f'R{i}', n), commas(lambda i: f'_ r{i}: R{i}', n), commas(lambda i: f'R{i} : Resolver', n),
                commas(lambda i: f'r{i}', n)))


def main():
    with open(sys.argv[1]) as f:
        interface = f.read().split('\n')
    out = ['// Generated by userland/AppIntents/gen-declarations.py; not kept in the repository.',
           'public import CoreLocation', 'public import CoreSpotlight', 'public import Foundation', 'public import UniformTypeIdentifiers', '']
    typed(interface, out)
    schemas(interface, out)
    units(interface, out)
    counted(out)
    print('\n'.join(out))


main()
