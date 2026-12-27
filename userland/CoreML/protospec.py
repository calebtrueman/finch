# SPDX-License-Identifier: MIT OR Apache-2.0
"""Reads coremltools' .proto files (the model format Apple publishes) into tables.

gen-spec.py makes the engine's C++ reader from them, and the tests' model writer
(userland/tests/coreml/models.py) encodes with them.
"""
import os
import re
import struct

SCALARS = {'double', 'float', 'int32', 'int64', 'uint32', 'uint64', 'bool', 'string', 'bytes'}


class Field:
    def __init__(self, name, number, type_, repeated=False, oneof=None, key=None):
        self.name, self.number, self.type = name, number, type_
        self.repeated, self.oneof, self.key = repeated, oneof, key  # key: a map's key type


class Message:
    def __init__(self, name, scope):
        self.name, self.scope = name, scope   # name: 'TreeEnsembleParameters.TreeNode'
        self.fields = []


class Spec:
    """messages: full name -> Message; enums: full name -> [(name, value)]."""

    def __init__(self, folder):
        self.messages, self.enums = {}, {}
        for f in sorted(os.listdir(folder)):
            if f.endswith('.proto'):
                self._parse(open(os.path.join(folder, f)).read())
        for m in self.messages.values():
            for field in m.fields:
                field.type = self._resolve(field.type, m.name)

    def _parse(self, text):
        text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
        text = re.sub(r'//[^\n]*', '', text)
        text = re.sub(r'\breserved\b[^;]*;', '', text)
        text = re.sub(r'\[\s*packed\s*=\s*true\s*\]', '', text)
        tokens = re.findall(r'"[^"]*"|[A-Za-z_][\w.]*|\d+|[{}=;<>,]', text)
        self._t, self._i = tokens, 0
        while self._i < len(tokens):
            t = self._next()
            if t == 'message':
                self._message('')
            elif t == 'enum':
                self._enum('')
            elif t in ('syntax', 'option', 'package', 'import'):
                while self._next() != ';':
                    pass
            elif t != ';':
                raise ValueError('unexpected ' + t)

    def _next(self):
        self._i += 1
        return self._t[self._i - 1]

    def _enum(self, scope):
        name = scope + self._next()
        assert self._next() == '{'
        values = []
        while (t := self._next()) != '}':
            if t == 'option':
                while self._next() != ';':
                    pass
                continue
            assert self._next() == '='
            values.append((t, int(self._next())))
            assert self._next() == ';'
        self.enums[name] = values

    def _message(self, scope):
        name = scope + self._next()
        assert self._next() == '{'
        m = self.messages[name] = Message(name, scope)
        self._body(m, None)

    def _body(self, m, oneof):
        while (t := self._next()) != '}':
            if t == ';':
                continue
            if t == 'message':
                self._message(m.name + '.')
            elif t == 'enum':
                self._enum(m.name + '.')
            elif t == 'oneof':
                n = self._next()
                assert self._next() == '{'
                self._body(m, n)
            else:
                repeated, key = t == 'repeated', None
                if repeated:
                    t = self._next()
                if t == 'map':
                    assert self._next() == '<'
                    key = self._next()
                    assert self._next() == ','
                    t = self._next()
                    assert self._next() == '>'
                    repeated = True
                n = self._next()
                assert self._next() == '=', (m.name, n)
                m.fields.append(Field(n, int(self._next()), t, repeated, oneof, key))
                assert self._next() == ';'

    def _resolve(self, t, scope):
        if t in SCALARS:
            return t
        t = re.sub(r'^(CoreMLModels|MILSpec|CoreML\.Specification)\.', '', t)
        parts = scope.split('.')
        for i in range(len(parts), -1, -1):
            full = '.'.join(parts[:i] + [t])
            if full in self.messages or full in self.enums:
                return full
        raise ValueError(f'{t} in {scope} is not defined')

    # Encoding, for the tests

    def encode(self, name, value):
        out = b''
        m = self.messages[name]
        known = {f.name: f for f in m.fields}
        for k, v in value.items():
            f = known[k]
            if f.key:
                items = v.items() if isinstance(v, dict) else v
                for mk, mv in items:
                    entry = self._field(1, f.key, mk) + self._field(2, f.type, mv)
                    out += self._field(f.number, 'bytes', entry)
            elif f.repeated and f.type not in ('string', 'bytes') and f.type not in self.messages:
                out += self._field(f.number, 'bytes', b''.join(self._scalar(f.type, x) for x in v))
            elif f.repeated:
                out += b''.join(self._field(f.number, f.type, x) for x in v)
            else:
                out += self._field(f.number, f.type, v)
        return out

    def _field(self, number, t, v):
        wire = {'double': 1, 'float': 5}.get(t, 0)
        if t in ('string', 'bytes') or t in self.messages:
            if t in self.messages:
                v = self.encode(t, v)
            elif isinstance(v, str):
                v = v.encode()
            return varint(number << 3 | 2) + varint(len(v)) + v
        return varint(number << 3 | wire) + self._scalar(t, v)

    def _scalar(self, t, v):
        if t == 'double':
            return struct.pack('<d', v)
        if t == 'float':
            return struct.pack('<f', v)
        if t in self.enums and isinstance(v, str):
            v = dict(self.enums[t])[v]
        return varint(int(v))


def varint(n):
    n &= (1 << 64) - 1
    out = bytearray()
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)
    return bytes(out)
