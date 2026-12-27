# SPDX-License-Identifier: MIT OR Apache-2.0
"""Writes little Core ML models for the tests, with coremltools' published format only.

Program: an ML Program built op by op. Every op names its result types, as MIL does.
save(): an .mlmodel, or an .mlpackage when the model keeps weights in a blob file.
"""
import json
import os
import random
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'userland', 'CoreML'))
from protospec import Spec  # noqa: E402

SPEC = Spec(os.environ.get('COREMLTOOLS_FORMAT', os.path.join(ROOT, 'build/src/coremltools/mlmodel/format')))

DT = {'bool': 'BOOL', 'str': 'STRING', 'f16': 'FLOAT16', 'f32': 'FLOAT32', 'f64': 'FLOAT64', 'i8': 'INT8',
      'i16': 'INT16', 'i32': 'INT32', 'i64': 'INT64', 'u8': 'UINT8', 'u16': 'UINT16', 'u32': 'UINT32',
      'i4': 'INT4', 'u4': 'UINT4', 'u3': 'UINT3', 'u2': 'UINT2', 'u1': 'UINT1', 'u6': 'UINT6'}
PACK = {'i8': 'b', 'u8': 'B', 'i16': 'h', 'u16': 'H', 'i32': 'i', 'u32': 'I', 'f16': 'e', 'f32': 'f'}
BITS = {'i4': 4, 'u4': 4, 'u3': 3, 'u2': 2, 'u1': 1, 'u6': 6}
BLOB = {'f16': 1, 'f32': 2, 'u8': 3, 'i8': 4, 'i16': 6, 'u16': 7, 'i4': 8, 'u1': 9, 'u2': 10, 'u4': 11,
        'u3': 12, 'u6': 13, 'i32': 14, 'u32': 15}
ARRAY = {'f16': 'FLOAT16', 'f32': 'FLOAT32', 'f64': 'DOUBLE', 'i32': 'INT32', 'i8': 'INT8'}


def count(shape):
    n = 1
    for d in shape:
        n *= d
    return n


def tensor_type(dtype, shape=()):
    if isinstance(dtype, dict):
        return dtype
    dims = [{'unknown': {}} if d is None else {'constant': {'size': d}} for d in shape]
    return {'tensorType': {'dataType': DT[dtype], 'rank': len(shape), 'dimensions': dims}}


def list_type(dtype, shape, length):
    return {'listType': {'type': tensor_type(dtype, shape),
                         'length': {'unknown': {}} if length is None else {'constant': {'size': length}}}}


def state_type(dtype, shape):
    return {'stateType': {'wrappedType': tensor_type(dtype, shape)}}


def pack(dtype, values):
    if dtype in BITS:
        bits, n = BITS[dtype], 0
        for i, v in enumerate(values):
            n |= (v & ((1 << bits) - 1)) << (i * bits)
        return n.to_bytes((len(values) * bits + 7) // 8, 'little')
    return struct.pack('<%d%s' % (len(values), PACK[dtype]), *values)


class C:
    """A constant: values in row-major order; blob=True keeps it in the weight file."""

    def __init__(self, dtype, shape, values, blob=False):
        self.dtype, self.shape, self.values, self.blob = dtype, tuple(shape), list(values), blob
        assert len(self.values) == count(shape), (dtype, shape, len(self.values))


class V(str):
    """The name of a value."""


def literal(v):
    if isinstance(v, C):
        return v
    if isinstance(v, bool):
        return C('bool', (), [v])
    if isinstance(v, int):
        return C('i32', (), [v])
    if isinstance(v, float):
        return C('f32', (), [v])
    if isinstance(v, str):
        return C('str', (), [v])
    if isinstance(v, (list, tuple)):
        first = v[0] if v else 0
        kind = 'bool' if isinstance(first, bool) else 'i32' if isinstance(first, int) else \
            'f32' if isinstance(first, float) else 'str'
        return C(kind, (len(v),), v)
    raise TypeError(v)


class Program:
    def __init__(self, inputs, opset='CoreML7', states=None, version=8):
        self.inputs, self.opset, self.states, self.version = inputs, opset, states or {}, version
        self.ops, self.stack, self.n, self.outputs = [], [], 0, {}
        self.types, self.blob, self.blobs = {}, bytearray(), 0

    def value(self, c):
        t = tensor_type(c.dtype, c.shape)
        if c.blob:
            raw = pack(c.dtype, c.values)
            if not self.blob:
                self.blob += bytes(64)
            at = len(self.blob)
            pad = (len(self.blob) + 64 + len(raw) + 63) // 64 * 64 - (at + 64 + len(raw))
            spare = len(raw) * 8 - len(c.values) * BITS[c.dtype] if c.dtype in BITS else 0
            self.blob += struct.pack('<IIQQQ4Q', 0xDEADBEEF, BLOB[c.dtype], len(raw), at + 64, spare, 0, 0, 0, 0)
            self.blob += raw + bytes(pad)
            self.blobs += 1
            return {'type': t, 'blobFileValue': {'fileName': '@model_path/weights/weight.bin', 'offset': at}}
        kind = {'f32': 'floats', 'f64': 'doubles', 'i32': 'ints', 'i64': 'longInts', 'bool': 'bools',
                'str': 'strings'}.get(c.dtype)
        tensor = {kind: {'values': c.values}} if kind else {'bytes': {'values': pack(c.dtype, c.values)}}
        return {'type': t, 'immediateValue': {'tensor': tensor}}

    def _emit(self, op):
        (self.stack[-1] if self.stack else self.ops).append(op)

    def const(self, c, name=None):
        c = literal(c)
        self.n += 1
        name = name or 'c%d' % self.n
        self._emit({'type': 'const', 'outputs': [{'name': name, 'type': tensor_type(c.dtype, c.shape)}],
                    'attributes': {'name': self.value(literal(name)), 'val': self.value(c)}})
        return V(name)

    def arg(self, v):
        if isinstance(v, V):
            return {'arguments': [{'name': str(v)}]}
        if isinstance(v, (list, tuple)) and any(isinstance(x, V) for x in v):
            return {'arguments': [{'name': str(x if isinstance(x, V) else self.const(x))} for x in v]}
        return {'arguments': [{'name': str(self.const(v))}]}

    def op(self, type_, out, blocks=(), name=None, attributes=None, **inputs):
        """out: (dtype, shape), a type, or a list of them for several results."""
        many = isinstance(out, list)
        outs = out if many else [out]
        self.n += 1
        base = name or 'v%d' % self.n
        args = {k.rstrip('_'): self.arg(v) for k, v in inputs.items()}
        names = [V('%s_%d' % (base, i)) for i in range(len(outs))] if many else [V(base)]
        op = {'type': type_, 'inputs': args,
              'outputs': [{'name': str(n), 'type': t if isinstance(t, dict) else tensor_type(*t)}
                          for n, t in zip(names, outs)],
              'attributes': dict({'name': self.value(literal(base))}, **(attributes or {}))}
        if blocks:
            op['blocks'] = list(blocks)
        self._emit(op)
        for n, t in zip(names, outs):
            self.types[n] = t
        return names if many else names[0]

    def block(self, inputs, body):
        """A nested block. body(*names) adds its ops and returns the results' names."""
        self.stack.append([])
        self.n += 1
        names = [V('b%d_%d' % (self.n, i)) for i in range(len(inputs))]
        results = body(*names)
        if isinstance(results, V):
            results = [results]
        ops = self.stack.pop()
        return {'inputs': [{'name': str(n), 'type': t if isinstance(t, dict) else tensor_type(*t)}
                           for n, t in zip(names, inputs)],
                'outputs': [str(r) for r in results], 'operations': ops}

    def out(self, *values, **named):
        for v in values:
            self.outputs[str(v)] = v
        for k, v in named.items():
            t = self.types[v]
            self.outputs[k] = self.op('identity', t, name=k, x=v)

    def model(self, descriptions=None, **extra):
        """The Model message. descriptions replaces the features' types by name."""
        descriptions = descriptions or {}

        def feature(name, t):
            if name in descriptions:
                return {'name': name, 'type': descriptions[name]}
            dtype, shape = t
            return {'name': name, 'type': {'multiArrayType': {'shape': list(shape), 'dataType': ARRAY[dtype]}}}
        function_inputs = [{'name': k, 'type': tensor_type(*t)} for k, t in self.inputs.items()]
        function_inputs += [{'name': k, 'type': state_type(*t)} for k, t in self.states.items()]
        description = {
            'input': [feature(k, t) for k, t in self.inputs.items()],
            'output': [feature(k, self.types[v]) for k, v in self.outputs.items()]}
        if self.states:
            description['state'] = [
                {'name': k, 'type': {'stateType': {'arrayType': feature(k, t)['type']['multiArrayType']}}}
                for k, t in self.states.items()]
        description.update(extra)
        return {'specificationVersion': self.version, 'description': description,
                'mlProgram': {'version': 1, 'functions': {'main': {
                    'inputs': function_inputs, 'opset': self.opset,
                    'block_specializations': {self.opset: {'outputs': [str(v) for v in self.outputs.values()],
                                                           'operations': self.ops}}}}}}

    def weights(self):
        if self.blob:
            self.blob[0:8] = struct.pack('<II', self.blobs, 2)
        return bytes(self.blob)


def save(folder, name, model, weights=None):
    data = SPEC.encode('Model', model)
    if weights is None:
        with open(os.path.join(folder, name + '.mlmodel'), 'wb') as f:
            f.write(data)
        return
    package = os.path.join(folder, name + '.mlpackage')
    inner = os.path.join(package, 'Data', 'com.apple.CoreML')
    os.makedirs(os.path.join(inner, 'weights'), exist_ok=True)
    ids = ['%08X-0000-4000-8000-%012X' % (sum(name.encode()), i) for i in (1, 2)]
    entries = {ids[0]: {'author': 'com.apple.CoreML', 'description': 'CoreML Model Specification',
                        'name': 'model.mlmodel', 'path': 'com.apple.CoreML/model.mlmodel'},
               ids[1]: {'author': 'com.apple.CoreML', 'description': 'CoreML Model Weights',
                        'name': 'weights', 'path': 'com.apple.CoreML/weights'}}
    with open(os.path.join(package, 'Manifest.json'), 'w') as f:
        json.dump({'fileFormatVersion': '1.0.0', 'itemInfoEntries': entries, 'rootModelIdentifier': ids[0]}, f)
    with open(os.path.join(inner, 'model.mlmodel'), 'wb') as f:
        f.write(data)
    with open(os.path.join(inner, 'weights', 'weight.bin'), 'wb') as f:
        f.write(weights)


def noise(seed, n, scale=1.0):
    r = random.Random(seed)
    return [round(r.uniform(-scale, scale), 4) for _ in range(n)]
