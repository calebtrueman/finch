#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Little ML Programs, one for each operation or mode, with inputs to run them on.

ops.py <folder> [filter]: writes NAME.mlpackage or .mlmodel, and NAME.in with the inputs
(one a line: name, type, shape, ":", values).
"""
import math
import os
import sys

from milwriter import C, Program, V, count, list_type, noise, save, state_type

CASES = []


def case(name, inputs, body, opset='CoreML7', floats=True, states=None, values=None):
    """body(p, d, names...) returns the results' names; d is the floating type."""
    for d in ('f32', 'f16') if floats else ('f32',):
        CASES.append((name + ('_f16' if d == 'f16' else ''), inputs, body, opset, d, states, values or {}))


VERSION = {'CoreML5': 6, 'CoreML6': 7, 'CoreML7': 8, 'CoreML8': 9}


def build(folder, which=''):
    os.makedirs(folder, exist_ok=True)
    for name, inputs, body, opset, d, states, values in CASES:
        if which not in name:
            continue
        if d == 'f16' and opset == 'CoreML5':
            continue        # (its models have no half-precision features)
        real = {k: (d if t == 'T' else t, s) for k, (t, s) in inputs.items()}
        held = {k: (d if t == 'T' else t, s) for k, (t, s) in (states or {}).items()}
        p = Program(real, opset=opset, states=held, version=VERSION[opset])
        out = body(p, d, *[V(k) for k in list(real) + list(held)])
        out = out if isinstance(out, (list, tuple)) else [out]
        named = {}
        for i, o in enumerate(out):
            t, s = p.types[o]
            if t not in ('f32', 'f16', 'i32'):
                o = p.op('cast', ('i32', s), x=o, dtype='int32')
            named['y%d' % i] = o
        p.out(**named)
        save(folder, name, p.model(), p.weights() or None)
        with open(os.path.join(folder, name + '.in'), 'w') as f:
            for i, (k, (t, s)) in enumerate(real.items()):
                v = values.get(k)
                if v is None:
                    v = noise(len(name) * 7 + i, count(s), 3) if t[0] == 'f' else [(j * 7 + i) % 11 - 3 for j in range(count(s))]
                f.write('%s %s %s : %s\n' % (k, t, ' '.join(map(str, s)), ' '.join(repr(x) for x in v)))


# Element by element
X = {'x': ('T', (3, 5))}
SPECIAL = {'x': [-3.5, -2.5, -1.5, -0.5, 0.0, 0.5, 1.5, 2.5, 3.5, 100.0, -100.0, 1e-3, 1.0, -1.0, 0.25]}
UNIT = {'x': [-1.0, -0.9, -0.5, -0.25, -0.01, 0.0, 0.01, 0.1, 0.25, 0.5, 0.75, 0.9, 0.99, 1.0, 0.3]}
POSITIVE = {'x': [0.01, 0.1, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 5.0, 10.0, 20.0, 50.0, 100.0, 0.2, 7.0]}
MODEST = {'x': [-5.0, -4.0, -3.0, -2.0, -1.0, 0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 0.1]}
for op, v in dict(abs=SPECIAL, sign=SPECIAL, square=MODEST, exp2=MODEST, acos=UNIT, asin=UNIT, atan=SPECIAL, cos=MODEST, cosh=MODEST,
                  sin=MODEST, sinh=MODEST, tan=MODEST, tanh=SPECIAL, exp=MODEST, erf=MODEST, round=SPECIAL, ceil=SPECIAL, floor=SPECIAL,
                  sqrt=POSITIVE, sigmoid=SPECIAL, silu=MODEST, relu=SPECIAL, relu6=SPECIAL, softplus=MODEST, softsign=MODEST,
                  identity=SPECIAL).items():
    case(op, X, lambda p, d, x, op=op: p.op(op, (d, (3, 5)), x=x), values=v)
case('atanh', X, lambda p, d, x: p.op('atanh', (d, (3, 5)), x=x), values={'x': [v * 0.95 for v in UNIT['x']]})
for op, e in (('inverse', 1e-4), ('log', 1e-3), ('rsqrt', 1e-3)):
    case(op, X, lambda p, d, x, op=op, e=e: p.op(op, (d, (3, 5)), x=x, epsilon=C(d, (), [e])), values=POSITIVE)
    case(op + '_default', X, lambda p, d, x, op=op: p.op(op, (d, (3, 5)), x=x, epsilon=C(d, (), [0.0])), values=POSITIVE)
for op, a, b in (('leaky_relu', .1, None), ('elu', .7, None), ('thresholded_relu', .5, None), ('threshold', .5, None),
                 ('linear_activation', 2., .5), ('clamped_relu', .2, 1.5), ('scaled_tanh', 1.7, .6), ('sigmoid_hard', .2, .5),
                 ('clip', -1., 1.5)):
    case(op, X, lambda p, d, x, op=op, a=a, b=b: p.op(op, (d, (3, 5)), x=x, alpha=C(d, (), [a]), **({} if b is None else {'beta': C(d, (), [b])})),
         values=MODEST)
for mode in ('EXACT', 'TANH_APPROXIMATION', 'SIGMOID_APPROXIMATION'):
    case('gelu_' + mode[0].lower(), X, lambda p, d, x, mode=mode: p.op('gelu', (d, (3, 5)), x=x, mode=mode), values=MODEST)
IMAGE = {'x': ('T', (2, 3, 4, 5))}
case('prelu', IMAGE, lambda p, d, x: p.op('prelu', (d, (2, 3, 4, 5)), x=x, alpha=C(d, (3,), [.1, .2, .3])))
case('softplus_parametric', IMAGE, lambda p, d, x: p.op('softplus_parametric', (d, (2, 3, 4, 5)), x=x, alpha=C(d, (3,), [1., .5, 2.]),
                                                       beta=C(d, (3,), [.5, 1., 2.])))
for axis in (-1, 1):
    case('softmax_%d' % abs(axis), IMAGE, lambda p, d, x, axis=axis: p.op('softmax', (d, (2, 3, 4, 5)), x=x, axis=axis))
XY = {'x': ('T', (2, 3, 4)), 'y': ('T', (3, 1))}
YV = {'y': [1.5, -2.0, 0.5]}
for op in ('add', 'sub', 'mul', 'real_div', 'maximum', 'minimum', 'floor_div', 'mod'):
    case(op, XY, lambda p, d, x, y, op=op: p.op(op, (d, (2, 3, 4)), x=x, y=y), values=YV)
case('pow', XY, lambda p, d, x, y: p.op('pow', (d, (2, 3, 4)), x=p.op('abs', (d, (2, 3, 4)), x=x), y=y), values=YV)
IXY = {'x': ('i32', (3, 4)), 'y': ('i32', (4,))}
IV = {'x': [7, -7, 8, -8, 5, -5, 9, -9, 0, 1, -1, 100], 'y': [2, 3, -3, -2]}
for op in ('add', 'sub', 'mul', 'floor_div', 'mod', 'maximum', 'minimum', 'real_div'):
    case(op + '_i32', IXY, lambda p, d, x, y, op=op: p.op(op, ('i32', (3, 4)), x=x, y=y), floats=False, values=IV)
for op in ('equal', 'not_equal', 'greater', 'greater_equal', 'less', 'less_equal'):
    case(op, {'x': ('T', (2, 3)), 'y': ('T', (3,))}, lambda p, d, x, y, op=op: p.op(op, ('bool', (2, 3)), x=x, y=y),
         values={'x': [1., 2., 3., 4., 5., 6.], 'y': [1., 2.5, 3.]})
for op in ('logical_and', 'logical_or', 'logical_xor'):
    case(op, IXY, lambda p, d, x, y, op=op: p.op(op, ('bool', (3, 4)), x=p.op('greater', ('bool', (3, 4)), x=x, y=0),
                                                 y=p.op('greater', ('bool', (4,)), x=y, y=0)), floats=False, values=IV)
case('logical_not', IXY, lambda p, d, x, y: p.op('logical_not', ('bool', (3, 4)), x=p.op('greater', ('bool', (3, 4)), x=x, y=y)),
     floats=False, values=IV)
case('cast_int', X, lambda p, d, x: p.op('cast', ('i32', (3, 5)), x=x, dtype='int32'), values=SPECIAL)
case('cast_bool', X, lambda p, d, x: p.op('logical_not', ('bool', (3, 5)), x=p.op('cast', ('bool', (3, 5)), x=x, dtype='bool')), values=SPECIAL)
case('select', XY, lambda p, d, x, y: p.op('select', (d, (2, 3, 4)), cond=p.op('greater', ('bool', (2, 3, 4)), x=x, y=y), a=x,
                                          b=p.op('mul', (d, (2, 3, 4)), x=x, y=C(d, (), [10.]))))
case('clip_i32', {'x': ('i32', (6,))}, lambda p, d, x: p.op('maximum', ('i32', (6,)), x=x, y=2), floats=False)

# Shapes
CUBE = {'x': ('T', (2, 3, 4))}
case('reshape', CUBE, lambda p, d, x: p.op('reshape', (d, (4, 6)), x=x, shape=[4, -1]))
case('reshape_zero', CUBE, lambda p, d, x: p.op('reshape', (d, (2, 4, 3)), x=x, shape=[0, 4, 3]))
case('transpose', CUBE, lambda p, d, x: p.op('transpose', (d, (4, 2, 3)), x=x, perm=[2, 0, 1]))
case('expand_dims', CUBE, lambda p, d, x: p.op('expand_dims', (d, (1, 2, 3, 4, 1)), x=x, axes=[0, -1]))
case('squeeze', {'x': ('T', (1, 3, 1, 2))}, lambda p, d, x: p.op('squeeze', (d, (1, 3, 2)), x=x, axes=[2]))
case('squeeze_all', {'x': ('T', (1, 3, 1, 2))}, lambda p, d, x: p.op('squeeze', (d, (3, 2)), x=x))
case('flatten2d', CUBE, lambda p, d, x: p.op('flatten2d', (d, (6, 4)), x=x, axis=2))
case('shape', CUBE, lambda p, d, x: p.op('shape', ('i32', (3,)), x=x), floats=False)
TWO = {'x': ('T', (2, 3)), 'y': ('T', (2, 3))}
case('concat', TWO, lambda p, d, x, y: p.op('concat', (d, (2, 6)), values=[x, y], axis=1, interleave=False))
case('concat_interleave', TWO, lambda p, d, x, y: p.op('concat', (d, (4, 3)), values=[x, y], axis=0, interleave=True))
case('stack', TWO, lambda p, d, x, y: p.op('stack', (d, (2, 2, 3)), values=[x, y], axis=1))
case('split_even', CUBE, lambda p, d, x: p.op('split', [(d, (2, 3, 2)), (d, (2, 3, 2))], x=x, num_splits=2, axis=2))
case('split_sizes', CUBE, lambda p, d, x: p.op('split', [(d, (2, 1, 4)), (d, (2, 2, 4))], x=x, split_sizes=[1, 2], axis=1))
case('slice_by_index', CUBE, lambda p, d, x: p.op('slice_by_index', (d, (1, 2, 2)), x=x, begin=[1, 0, 3], end=[2, 2, 0], stride=[1, 1, -2],
                                                 begin_mask=[False] * 3, end_mask=[False] * 3, squeeze_mask=[False] * 3))
case('slice_masks', CUBE, lambda p, d, x: p.op('slice_by_index', (d, (2, 2)), x=x, begin=[5, 1, 1], end=[0, 0, 3], stride=[1, 1, 1],
                                              begin_mask=[True, False, False], end_mask=[True, False, False],
                                              squeeze_mask=[False, True, False]))
case('slice_by_size', CUBE, lambda p, d, x: p.op('slice_by_size', (d, (1, 3, 2)), x=x, begin=[1, 0, 2], size=[1, -1, 2]))
case('slice_update', {'x': ('T', (2, 3, 4)), 'u': ('T', (2, 2, 2))}, lambda p, d, x, u: p.op(
    'slice_update', (d, (2, 3, 4)), x=x, update=u, begin=[0, 1, 0], end=[2, 3, 4], stride=[1, 1, 2]), opset='CoreML8')
case('tile', TWO, lambda p, d, x, y: p.op('tile', (d, (4, 9)), x=x, reps=[2, 3]))
for mode in ('constant', 'reflect', 'replicate'):
    case('pad_' + mode, {'x': ('T', (1, 2, 4, 5))}, lambda p, d, x, mode=mode: p.op(
        'pad', (d, (1, 2, 7, 6)), x=x, pad=[1, 2, 1, 0], mode=mode, constant_val=C(d, (), [1.5])))
case('reverse', CUBE, lambda p, d, x: p.op('reverse', (d, (2, 3, 4)), x=x, axes=[0, 2]))
case('reverse_sequence', {'x': ('T', (3, 4))}, lambda p, d, x: p.op('reverse_sequence', (d, (3, 4)), x=x, lengths=[1, 3, 4], seq_axis=1, batch_axis=0))
DEEP = {'x': ('T', (2, 8, 4, 6))}
case('depth_to_space', DEEP, lambda p, d, x: p.op('depth_to_space', (d, (2, 2, 8, 12)), x=x, block_size=2))
case('space_to_depth', DEEP, lambda p, d, x: p.op('space_to_depth', (d, (2, 32, 2, 3)), x=x, block_size=2))
case('pixel_shuffle', DEEP, lambda p, d, x: p.op('pixel_shuffle', (d, (2, 2, 8, 12)), x=x, upscale_factor=2))
case('pixel_unshuffle', DEEP, lambda p, d, x: p.op('pixel_unshuffle', (d, (2, 32, 2, 3)), x=x, downscale_factor=C('u32', (), [2])))
case('space_to_batch', {'x': ('T', (1, 2, 4, 5))}, lambda p, d, x: p.op('space_to_batch', (d, (4, 2, 2, 3)), x=x, block_shape=[2, 2],
                                                                       paddings=C('i32', (2, 2), [0, 0, 1, 0])))
case('batch_to_space', {'x': ('T', (4, 2, 2, 3))}, lambda p, d, x: p.op('batch_to_space', (d, (1, 2, 4, 5)), x=x, block_shape=[2, 2],
                                                                       crops=C('i32', (2, 2), [0, 0, 1, 0])))
case('sliding_windows', {'x': ('T', (2, 7, 2))}, lambda p, d, x: p.op('sliding_windows', (d, (2, 3, 3, 2)), x=x, axis=1, size=3, stride=2))
case('crop', {'x': ('T', (1, 2, 5, 6))}, lambda p, d, x: p.op('crop', (d, (1, 2, 3, 3)), x=x, crop_height=[1, 1], crop_width=[1, 2]))
case('gather', CUBE, lambda p, d, x: p.op('gather', (d, (2, 2, 2, 4)), x=x, indices=C('i32', (2, 2), [2, 0, 1, 2]), axis=1, batch_dims=0,
                                         validate_indices=False))
case('gather_batch', CUBE, lambda p, d, x: p.op('gather', (d, (2, 2, 4)), x=x, indices=C('i32', (2, 2), [2, 0, 1, 2]), axis=1, batch_dims=1,
                                               validate_indices=False))
case('gather_nd', CUBE, lambda p, d, x: p.op('gather_nd', (d, (2, 4)), x=x, indices=C('i32', (2, 2), [1, 0, 0, 2]), batch_dims=0,
                                            validate_indices=False))
case('gather_along_axis', CUBE, lambda p, d, x: p.op('gather_along_axis', (d, (2, 2, 4)), x=x, indices=C(
    'i32', (2, 2, 4), [2, 0, 1, 2, 0, 0, 1, 1, 2, 2, 2, 0, 1, 0, 1, 0]), axis=1, validate_indices=False))
for mode in ('update', 'add', 'sub', 'mul', 'div', 'max', 'min'):
    case('scatter_' + mode, {'x': ('T', (4, 3)), 'u': ('T', (2, 3))}, lambda p, d, x, u, mode=mode: p.op(
        'scatter', (d, (4, 3)), data=x, indices=[2, 0], updates=u, axis=0, mode=mode, validate_indices=False))
    case('scatter_along_axis_' + mode, {'x': ('T', (3, 4)), 'u': ('T', (3, 2))}, lambda p, d, x, u, mode=mode: p.op(
        'scatter_along_axis', (d, (3, 4)), data=x, indices=C('i32', (3, 2), [0, 3, 2, 1, 1, 0]), updates=u, axis=1, mode=mode,
        validate_indices=False))
    case('scatter_nd_' + mode, {'x': ('T', (3, 4)), 'u': ('T', (3,))}, lambda p, d, x, u, mode=mode: p.op(
        'scatter_nd', (d, (3, 4)), data=x, indices=C('i32', (3, 2), [0, 3, 2, 1, 1, 0]), updates=u, mode=mode, validate_indices=False))
case('band_part', {'x': ('T', (2, 4, 4))}, lambda p, d, x: p.op('band_part', (d, (2, 4, 4)), x=x, lower=1, upper=0))
case('cumsum', CUBE, lambda p, d, x: p.op('cumsum', (d, (2, 3, 4)), x=x, axis=1, exclusive=False, reverse=False))
case('cumsum_other', CUBE, lambda p, d, x: p.op('cumsum', (d, (2, 3, 4)), x=x, axis=2, exclusive=True, reverse=True))
case('fill', CUBE, lambda p, d, x: p.op('add', (d, (2, 3, 4)), x=x, y=p.op('fill', (d, (3, 4)), shape=[3, 4], value=C(d, (), [2.5]))))
case('fill_like', CUBE, lambda p, d, x: p.op('fill_like', (d, (2, 3, 4)), ref_tensor=x, value=C(d, (), [2.5])))
case('one_hot', {'x': ('i32', (4,))}, lambda p, d, x: p.op('one_hot', (d, (4, 5)), indices=x, one_hot_vector_size=5, axis=-1,
                                                          on_value=C(d, (), [2.]), off_value=C(d, (), [-1.])), values={'x': [0, 3, 4, 1]})
case('one_hot_outside', {'x': ('i32', (4,))}, lambda p, d, x: p.op('one_hot', ('f32', (5, 4)), indices=x, one_hot_vector_size=5, axis=0,
                                                                  on_value=1., off_value=0.), values={'x': [-1, 3, 7, 1]}, floats=False)
case('range_1d', {'x': ('T', (4,))}, lambda p, d, x: p.op('add', (d, (4,)), x=x, y=p.op(
    'range_1d', (d, (4,)), start=C(d, (), [1.]), end=C(d, (), [2.8]), step=C(d, (), [.5]))))
case('argsort', CUBE, lambda p, d, x: p.op('argsort', ('i32', (2, 3, 4)), x=x, axis=1, ascending=False))
case('topk', CUBE, lambda p, d, x: p.op('topk', [(d, (2, 3, 2)), ('i32', (2, 3, 2))], x=x, k=2, axis=-1, ascending=False, sort=True,
                                       return_indices=True, output_indices_dtype='int32'))
case('topk_ascending', CUBE, lambda p, d, x: p.op('topk', [(d, (2, 2, 4)), ('i32', (2, 2, 4))], x=x, k=2, axis=1, ascending=True, sort=True,
                                                 return_indices=True, output_indices_dtype='int32'))
for op in ('sum', 'mean', 'max', 'min', 'prod', 'l1_norm', 'l2_norm', 'sum_square', 'log_sum', 'log_sum_exp'):
    for name, axes, keep, shape in (('', [1], False, (2, 4)), ('_keep', [0, 2], True, (1, 3, 1))):
        case('reduce_%s%s' % (op, name), CUBE, lambda p, d, x, op=op, axes=axes, keep=keep, shape=shape: p.op(
            'reduce_' + op, (d, shape), x=p.op('abs', (d, (2, 3, 4)), x=x) if op == 'log_sum' else x, axes=axes, keep_dims=keep))
for op in ('sum', 'max', 'min', 'prod', 'mean'):
    case('reduce_%s_i32' % op, {'x': ('i32', (3, 4))}, lambda p, d, x, op=op: p.op('reduce_' + op, ('i32', (3,)), x=x, axes=[1], keep_dims=False),
         floats=False)
for op in ('reduce_argmax', 'reduce_argmin'):
    case(op, CUBE, lambda p, d, x, op=op: p.op(op, ('i32', (2, 4)), x=x, axis=1, keep_dims=False, output_dtype='int32'))

# Networks
W = noise(5, 4 * 3 * 3 * 3)
CONV = {'x': ('T', (2, 3, 9, 8))}


def conv(name, out, inputs=CONV, weight=(4, 3, 3, 3), bias=True, **k):
    def body(p, d, x):
        more = {'bias': C(d, (weight[0],), noise(9, weight[0]))} if bias else {}
        return p.op('conv', (d, out), x=x, weight=C(d, weight, noise(5, count(weight)), blob=True), **more, **k)
    case('conv_' + name, inputs, body)


conv('valid', (2, 4, 7, 6), strides=[1, 1], pad_type='valid', pad=[0] * 4, dilations=[1, 1], groups=1)
conv('same', (2, 4, 5, 4), strides=[2, 2], pad_type='same', pad=[0] * 4, dilations=[1, 1], groups=1)
conv('same_lower', (2, 4, 5, 4), strides=[2, 2], pad_type='same_lower', pad=[0] * 4, dilations=[1, 1], groups=1)
conv('custom', (2, 4, 4, 9), strides=[2, 1], pad_type='custom', pad=[1, 0, 2, 3], dilations=[1, 2], groups=1)
conv('depthwise', (2, 3, 9, 8), weight=(3, 1, 3, 3), strides=[1, 1], pad_type='same', pad=[0] * 4, dilations=[1, 1], groups=3)
conv('depthwise_wide', (2, 6, 5, 4), weight=(6, 1, 3, 3), strides=[2, 2], pad_type='same', pad=[0] * 4, dilations=[1, 1], groups=3)
conv('pointwise', (2, 5, 9, 8), weight=(5, 3, 1, 1), bias=False, strides=[1, 1], pad_type='valid', pad=[0] * 4, dilations=[1, 1], groups=1)
conv('groups', (1, 4, 6, 6), inputs={'x': ('T', (1, 4, 6, 6))}, weight=(4, 2, 3, 3), strides=[1, 1], pad_type='same', pad=[0] * 4,
     dilations=[1, 1], groups=2)
conv('1d', (2, 4, 10), inputs={'x': ('T', (2, 3, 12))}, weight=(4, 3, 3), strides=[1], pad_type='valid', pad=[0, 0], dilations=[1], groups=1)
conv('3d', (1, 2, 3, 4, 5), inputs={'x': ('T', (1, 2, 5, 6, 7))}, weight=(2, 2, 3, 3, 3), strides=[1] * 3, pad_type='valid', pad=[0] * 6,
     dilations=[1] * 3, groups=1)


def transposed(name, out, weight=(3, 4, 3, 3), x=(1, 3, 5, 4), **k):
    case('conv_transpose_' + name, {'x': ('T', x)}, lambda p, d, x: p.op(
        'conv_transpose', (d, out), x=x, weight=C(d, weight, noise(5, count(weight))), bias=C(d, (out[1],), noise(9, out[1])), **k))


transposed('valid', (1, 4, 11, 9), strides=[2, 2], pad_type='valid', pad=[0] * 4, dilations=[1, 1], groups=1)
transposed('custom', (1, 4, 9, 8), strides=[2, 2], pad_type='custom', pad=[1, 1, 0, 1], dilations=[1, 1], groups=1)
transposed('same', (1, 4, 10, 8), strides=[2, 2], pad_type='same', pad=[0] * 4, dilations=[1, 1], groups=1)
transposed('output', (1, 4, 10, 8), strides=[2, 2], pad_type='custom', pad=[1, 1, 1, 1], dilations=[1, 1], groups=1, output_shape=[1, 4, 10, 8])
transposed('groups', (1, 4, 11, 9), weight=(4, 2, 3, 3), x=(1, 4, 5, 4), strides=[2, 2], pad_type='valid', pad=[0] * 4, dilations=[1, 1], groups=2)
transposed('1d', (1, 2, 11), weight=(3, 2, 3), x=(1, 3, 5), strides=[2], pad_type='valid', pad=[0] * 2, dilations=[1], groups=1)
for op in ('max_pool', 'avg_pool', 'l2_pool'):
    more = {'exclude_padding_from_average': False} if op == 'avg_pool' else {}
    for name, out, k in (('valid', (2, 3, 4, 3), dict(pad_type='valid', pad=[0] * 4, ceil_mode=False)),
                         ('same', (2, 3, 5, 4), dict(pad_type='same', pad=[0] * 4, ceil_mode=False)),
                         ('custom', (2, 3, 5, 4), dict(pad_type='custom', pad=[1, 1, 1, 0], ceil_mode=False)),
                         ('same_lower', (2, 3, 5, 4), dict(pad_type='same_lower', pad=[0] * 4, ceil_mode=False)),
                         ('ceil', (2, 3, 4, 4), dict(pad_type='valid', pad=[0] * 4, ceil_mode=True))):
        if op == 'l2_pool' and name != 'valid':
            continue
        case('%s_%s' % (op, name), CONV, lambda p, d, x, op=op, out=out, k=k, more=more: p.op(
            op, (d, out), x=x, kernel_sizes=[3, 3], strides=[2, 2], **k, **more))
case('avg_pool_exclude', CONV, lambda p, d, x: p.op('avg_pool', (d, (2, 3, 5, 4)), x=x, kernel_sizes=[3, 3], strides=[2, 2], pad_type='custom',
                                                   pad=[1, 1, 1, 0], ceil_mode=False, exclude_padding_from_average=True))
case('avg_pool_custom_after', CONV, lambda p, d, x: p.op('avg_pool', (d, (2, 3, 4, 5)), x=x, kernel_sizes=[3, 3], strides=[2, 2], pad_type='custom',
                                                        pad=[0, 1, 1, 2], ceil_mode=False, exclude_padding_from_average=False))
for kind in ('same', 'same_lower'):
    case('avg_pool_%s_4' % kind, CONV, lambda p, d, x, kind=kind: p.op('avg_pool', (d, (2, 3, 9, 8)), x=x, kernel_sizes=[4, 4], strides=[1, 1],
                                                                      pad_type=kind, pad=[0] * 4, ceil_mode=False, exclude_padding_from_average=False))
case('max_pool_1d', {'x': ('T', (1, 2, 9))}, lambda p, d, x: p.op('max_pool', (d, (1, 2, 4)), x=x, kernel_sizes=[3], strides=[2], pad_type='valid',
                                                                 pad=[0, 0], ceil_mode=False))
case('batch_norm', IMAGE, lambda p, d, x: p.op('batch_norm', (d, (2, 3, 4, 5)), x=x, mean=C(d, (3,), [.1, -.2, .3]), variance=C(d, (3,), [1., 2., .5]),
                                              gamma=C(d, (3,), [1., 2., 3.]), beta=C(d, (3,), [0., .5, 1.]), epsilon=C(d, (), [1e-3])))
case('instance_norm', IMAGE, lambda p, d, x: p.op('instance_norm', (d, (2, 3, 4, 5)), x=x, gamma=C(d, (3,), [1., 2., 3.]),
                                                 beta=C(d, (3,), [0., .5, 1.]), epsilon=C(d, (), [1e-3])))
case('layer_norm', IMAGE, lambda p, d, x: p.op('layer_norm', (d, (2, 3, 4, 5)), x=x, axes=[-1], gamma=C(d, (5,), [1., 2., 3., 1., 1.]),
                                              beta=C(d, (5,), [0., .5, 1., 0., 0.]), epsilon=C(d, (), [1e-3])))
case('layer_norm_channel', IMAGE, lambda p, d, x: p.op('layer_norm', (d, (2, 3, 4, 5)), x=x, axes=[1], gamma=C(d, (3,), [1., 2., 3.]),
                                                      epsilon=C(d, (), [1e-3])))
case('l2_norm', IMAGE, lambda p, d, x: p.op('l2_norm', (d, (2, 3, 4, 5)), x=x, epsilon=C(d, (), [1e-3])))
case('local_response_norm', {'x': ('T', (1, 6, 3, 3))}, lambda p, d, x: p.op('local_response_norm', (d, (1, 6, 3, 3)), x=x, size=3,
                                                                            alpha=C(d, (), [.3]), beta=C(d, (), [.75]), k=C(d, (), [1.5])))
case('linear', {'x': ('T', (4, 6))}, lambda p, d, x: p.op('linear', (d, (4, 5)), x=x, weight=C(d, (5, 6), noise(3, 30)), bias=C(d, (5,), noise(4, 5))))
MM = {'x': ('T', (2, 1, 4, 3)), 'y': ('T', (5, 3, 4))}
case('matmul', MM, lambda p, d, x, y: p.op('matmul', (d, (2, 5, 4, 4)), x=x, y=y, transpose_x=False, transpose_y=False))
case('matmul_transposed', MM, lambda p, d, x, y: p.op('matmul', (d, (2, 5, 3, 3)), x=x, y=y, transpose_x=True, transpose_y=True))
case('einsum_4d', {'x': ('T', (2, 3, 4, 5)), 'y': ('T', (2, 5, 4, 6))}, lambda p, d, x, y: p.op(
    'einsum', (d, (2, 3, 4, 6)), values=[x, y], equation='nchw,nwhu->nchu'))
case('attention', {'q': ('T', (1, 2, 4, 6)), 'k': ('T', (1, 2, 5, 6)), 'v': ('T', (1, 2, 5, 3)), 'm': ('T', (4, 5))}, lambda p, d, q, k, v, m: p.op(
    'scaled_dot_product_attention', (d, (1, 2, 4, 3)), query=q, key=k, value=v, attn_mask=m), opset='CoreML8')
case('attention_bool', {'q': ('T', (1, 2, 4, 6)), 'k': ('T', (1, 2, 5, 6)), 'v': ('T', (1, 2, 5, 3)), 'm': ('i32', (4, 5))}, lambda p, d, q, k, v, m: p.op(
    'scaled_dot_product_attention', (d, (1, 2, 4, 3)), query=q, key=k, value=v, attn_mask=p.op('greater', ('bool', (4, 5)), x=m, y=1)), opset='CoreML8')

# Recurrent layers: 5 steps, 2 sequences, 3 inputs, 4 outputs
SEQ = {'x': ('T', (5, 2, 3))}


def recurrent(name, op, gates, direction, every, opset='CoreML7', **k):
    both = 2 if direction == 'bidirectional' else 1

    def body(p, d, x):
        h = {'initial_h': C(d, (2, 4 * both), noise(1, 8 * both))}
        if op == 'lstm':
            h['initial_c'] = C(d, (2, 4 * both), noise(2, 8 * both))
        w = {}
        for back in ('', '_back')[:both]:
            w['weight_ih' + back] = C(d, (4 * gates, 3), noise(11 + len(back), 12 * gates))
            w['weight_hh' + back] = C(d, (4 * gates, 4), noise(12 + len(back), 16 * gates))
            w['bias' + back] = C(d, (4 * gates,), noise(13 + len(back), 4 * gates))
        out = [(d, (5 if every else 1, 2, 4 * both)), (d, (2, 4 * both))] + ([(d, (2, 4 * both))] if op == 'lstm' else [])
        extra = {a: (C(d, b.shape, b.values) if isinstance(b, C) else b) for a, b in k.items()}
        return p.op(op, out, x=x, direction=direction, output_sequence=every, **h, **w, **extra)
    case(name, SEQ, body, opset=opset)


L = dict(recurrent_activation='sigmoid', cell_activation='tanh', activation='tanh')
recurrent('lstm', 'lstm', 4, 'forward', True, **L)
recurrent('lstm_last', 'lstm', 4, 'reverse', False, **L)
recurrent('lstm_reverse', 'lstm', 4, 'reverse', True, **L)
recurrent('gru_reverse_every', 'gru', 3, 'reverse', True, recurrent_activation='sigmoid', activation='tanh')
recurrent('lstm_both', 'lstm', 4, 'bidirectional', True, **L)
recurrent('lstm_both_last', 'lstm', 4, 'bidirectional', False, **L)
recurrent('lstm_peephole', 'lstm', 4, 'forward', True, peephole=C('f32', (12,), noise(20, 12)), **L)
recurrent('lstm_clip', 'lstm', 4, 'forward', True, clip=C('f32', (), [.5]), **L)
recurrent('gru', 'gru', 3, 'forward', True, recurrent_activation='sigmoid', activation='tanh')
recurrent('gru_reverse', 'gru', 3, 'reverse', False, recurrent_activation='sigmoid', activation='tanh')
recurrent('gru_last', 'gru', 3, 'forward', False, recurrent_activation='sigmoid', activation='tanh')
recurrent('gru_after', 'gru', 3, 'forward', True, recurrent_activation='sigmoid', activation='tanh', reset_after=True, opset='CoreML8')
recurrent('gru_before_last', 'gru', 3, 'reverse', False, recurrent_activation='sigmoid', activation='tanh', reset_after=False, opset='CoreML8')
recurrent('gru_biases', 'gru', 3, 'forward', True, recurrent_activation='sigmoid', activation='tanh', reset_after=True, input_bias=C('f32', (12,), noise(21, 12)), opset='CoreML8')
recurrent('gru_hard', 'gru', 3, 'forward', True, recurrent_activation='hard_sigmoid', activation='relu')
recurrent('rnn', 'rnn', 1, 'forward', True, activation='tanh')
recurrent('rnn_relu', 'rnn', 1, 'reverse', True, activation='relu')

# Images
PICTURE = {'x': ('T', (1, 2, 4, 5))}
case('upsample_nearest', PICTURE, lambda p, d, x: p.op('upsample_nearest_neighbor', (d, (1, 2, 8, 15)), x=x, scale_factor_height=2, scale_factor_width=3))
case('resize_nearest', PICTURE, lambda p, d, x: p.op('resize_nearest_neighbor', (d, (1, 2, 7, 3)), x=x, target_size_height=7, target_size_width=3),
     opset='CoreML6')
for corners, half in ((True, False), (False, True), (False, False)):
    case('upsample_bilinear_%d%d' % (corners, half), PICTURE, lambda p, d, x, corners=corners, half=half: p.op(
        'upsample_bilinear', (d, (1, 2, 8, 15)), x=x, scale_factor_height=2., scale_factor_width=3., align_corners=corners, half_pixel_centers=half))
MODES = ('DEFAULT', 'STRICT_ALIGN_CORNERS', 'ALIGN_CORNERS', 'OFFSET_CORNERS', 'UNALIGN_CORNERS')
BOXES = [0.5, 1.0, 2.5, 3.0, 0.0, 0.0, 3.0, 4.0]
for i, mode in enumerate(MODES):
    case('resize_bilinear_%d' % i, PICTURE, lambda p, d, x, mode=mode: p.op('resize_bilinear', (d, (1, 2, 7, 3)), x=x, target_size_height=7,
                                                                           target_size_width=3, sampling_mode=mode), opset='CoreML6')
    case('resize_bilinear_one_%d' % i, PICTURE, lambda p, d, x, mode=mode: p.op('resize_bilinear', (d, (1, 2, 1, 1)), x=x, target_size_height=1,
                                                                               target_size_width=1, sampling_mode=mode), opset='CoreML6')
    case('resize_%d' % i, PICTURE, lambda p, d, x, mode=mode: p.op(
        'resize', (d, (1, 2, 7, 3)), x=x, shape=[7, 3], resized_dims=C('u32', (), [2]), interpolation_mode='LINEAR', sampling_mode=mode))
    if i == 4:
        continue        # (Apple's ignores the boxes)
    case('crop_resize_%d' % i, PICTURE, lambda p, d, x, mode=mode: p.op(
        'crop_resize', (d, (2, 2, 3, 4)), x=x, boxes=C(d, (2, 4), BOXES), box_indices=C('i32', (2,), [0, 0]), target_height=3, target_width=4,
        normalized_coordinates=False, spatial_scale=1., box_coordinate_mode='CORNERS_HEIGHT_FIRST', sampling_mode=mode,
        pad_value=C(d, (), [0.])))
    case('crop_resize_one_%d' % i, PICTURE, lambda p, d, x, mode=mode: p.op(
        'crop_resize', (d, (2, 2, 1, 1)), x=x, boxes=C(d, (2, 4), BOXES), box_indices=C('i32', (2,), [0, 0]), target_height=1, target_width=1,
        normalized_coordinates=False, spatial_scale=1., box_coordinate_mode='CORNERS_HEIGHT_FIRST', sampling_mode=mode,
        pad_value=C(d, (), [0.])))
case('resize_near', PICTURE, lambda p, d, x: p.op('resize', (d, (1, 2, 7, 3)), x=x, shape=[7, 3], resized_dims=C('u32', (), [2]),
                                                 interpolation_mode='NEAREST_NEIGHBOR', sampling_mode='DEFAULT'))
case('crop_resize_old', {'x': ('T', (2, 2, 4, 5))}, lambda p, d, x: p.op(
    'crop_resize', (d, (2, 2, 2, 3, 4)), x=x, roi=C(d, (2, 1, 4, 1, 1), BOXES), target_height=3, target_width=4, normalized_coordinates=False,
    spatial_scale=1., box_coordinate_mode='CORNERS_WIDTH_FIRST', sampling_mode='ALIGN_CORNERS'), opset='CoreML5')
case('crop_resize_centre', PICTURE, lambda p, d, x: p.op(
    'crop_resize', (d, (1, 2, 3, 4)), x=x, boxes=C(d, (1, 4), [.5, .5, .5, 1.5]), box_indices=C('i32', (1,), [0]), target_height=3, target_width=4,
    normalized_coordinates=True, spatial_scale=1., box_coordinate_mode='CENTER_SIZE_HEIGHT_FIRST', sampling_mode='ALIGN_CORNERS',
    pad_value=C(d, (), [9.])))
COORDS = {'x': ('T', (1, 2, 4, 5)), 'at': ('T', (1, 3, 4, 2))}
AT = {'at': [-1.0, -1.0, 0.0, 0.0, 0.3, -0.7, 1.0, 1.0, 1.3, 0.2, -1.6, 0.5, 0.1, 2.1, 0.75, -1.2, 0.5, 0.5, -0.5, 0.25, 0.9, 0.95, -0.1, -0.2]}
for padding in ('constant', 'border', 'reflection', 'symmetric'):
    for kind in ('bilinear', 'nearest'):
        for corners in (True, False):
            case('resample_%s_%s_%d' % (padding, kind, corners), COORDS, lambda p, d, x, at, padding=padding, kind=kind, corners=corners: p.op(
                'resample', (d, (1, 2, 3, 4)), x=x, coordinates=at, sampling_mode=kind, padding_mode=padding, padding_value=C(d, (), [0.]),
                coordinates_mode='normalized_minus_one_to_one', align_corners=corners), values=AT)
case('resample_pixels', COORDS, lambda p, d, x, at: p.op(
    'resample', (d, (1, 2, 3, 4)), x=x, coordinates=at, sampling_mode='bilinear', padding_mode='constant', padding_value=C(d, (), [0.]),
    coordinates_mode='unnormalized', align_corners=True), values=AT)
case('affine', PICTURE, lambda p, d, x: p.op(
    'affine', (d, (1, 2, 3, 4)), x=x, transform_matrix=C(d, (1, 6), [.8, .3, .1, -.2, .9, -.1]), output_height=3, output_width=4,
    sampling_mode='bilinear', padding_mode='constant', padding_value=C(d, (), [0.]), coordinates_mode='normalized_minus_one_to_one', align_corners=True))
NMS = {'b': ('T', (1, 5, 4)), 's': ('T', (1, 5, 2))}
NV = {'b': [1.0, 1.0, 2.0, 2.0, 1.1, 1.0, 2.0, 2.0, 5.0, 5.0, 1.0, 1.0, 1.0, 1.3, 2.0, 2.0, 9.0, 9.0, 2.0, 2.0],
      's': [0.9, 0.1, 0.8, 0.3, 0.1, 0.7, 0.2, 0.85, 0.05, 0.04]}
for every in (False, True):
    case('nms_%d' % every, NMS, lambda p, d, b, s, every=every: p.op(
        'non_maximum_suppression', [(d, (1, 4, 4)), (d, (1, 4, 2)), ('i32', (1, 4)), ('i32', (1,))], boxes=b, scores=s,
        iou_threshold=C(d, (), [.4]), score_threshold=C(d, (), [.06]), max_boxes=4, per_class_suppression=every), values=NV, opset='CoreML6')
case('nms_new', {'b': ('T', (1, 4, 5)), 's': ('T', (1, 2, 5))}, lambda p, d, b, s: p.op(
    'non_maximum_suppression', [(d, (1, 4, 4)), (d, (1, 2, 4)), ('i32', (1, 4))], boxes=b, scores=s,
    iou_threshold=C(d, (), [.4]), max_boxes=4, per_class_suppression=False),
    values={'b': [NV['b'][j * 4 + i] for i in range(4) for j in range(5)], 's': [NV['s'][j * 2 + i] for i in range(2) for j in range(5)]})

# Quantization and compressed constants
case('quantize', X, lambda p, d, x: p.op('dequantize', (d, (3, 5)), input=p.op(
    'quantize', ('i8', (3, 5)), input=x, scale=C(d, (3,), [.1, .5, 1.]), zero_point=C('i8', (3,), [1, 0, -3]), axis=0, output_dtype='int8'),
    scale=C(d, (3,), [.1, .5, 1.]), zero_point=C('i8', (3,), [1, 0, -3]), axis=0), values=SPECIAL)
case('quantize_unsigned', X, lambda p, d, x: p.op('dequantize', (d, (3, 5)), input=p.op(
    'quantize', ('u8', (3, 5)), input=x, scale=C(d, (), [.25]), zero_point=C('u8', (), [10]), output_dtype='uint8'),
    scale=C(d, (), [.25]), zero_point=C('u8', (), [10])), values=SPECIAL)


def constant(name, make, shape=(4, 6), opset='CoreML7'):
    case('constexpr_' + name, {'x': ('T', shape)}, lambda p, d, x: p.op('add', (d, shape), x=x, y=make(p, d)), opset=opset)


def attributes(p, **k):
    return {'attributes': {n: p.value(v) for n, v in k.items()}}


constant('affine', lambda p, d: p.op('constexpr_affine_dequantize', (d, (4, 6)), **attributes(
    p, quantized_data=C('i8', (4, 6), range(-12, 12), blob=True), zero_point=C('i8', (4,), [0, 1, 2, -3]), scale=C(d, (4,), [.1, .2, .3, .4]),
    axis=C('i32', (), [0]))))
constant('palette', lambda p, d: p.op('constexpr_lut_to_dense', (d, (4, 6)), **attributes(
    p, indices=C('u8', (6,), [0b11100100, 0b00011011, 27, 99, 200, 7], blob=True), lut=C(d, (4,), [-1., 0., .5, 2.]), shape=C('u32', (2,), [4, 6]))))
constant('sparse', lambda p, d: p.op('constexpr_sparse_to_dense', (d, (4, 6)), **attributes(
    p, nonzero_data=C(d, (6,), noise(1, 6), blob=True), mask=C('u8', (3,), [0b00100101, 0b10000000, 0b00010001], blob=True),
    shape=C('u32', (2,), [4, 6]))))
constant('int4', lambda p, d: p.op('constexpr_blockwise_shift_scale', (d, (4, 6)), data=C('i4', (4, 6), [i % 16 - 8 for i in range(24)], blob=True),
                                  scale=C(d, (2, 3), [.1, .2, .3, .4, .5, .6], blob=True), offset=C('i4', (2, 3), [0, 1, 2, 3, -4, 5], blob=True)),
         opset='CoreML8')
constant('palettes', lambda p, d: p.op('constexpr_lut_to_dense', (d, (4, 6)), indices=C('u2', (4, 6), [i * 7 % 4 for i in range(24)], blob=True),
                                      lut=C(d, (2, 1, 4, 1), noise(6, 8), blob=True)), opset='CoreML8')
constant('palette_vectors', lambda p, d: p.op(
    'constexpr_lut_to_dense', (d, (4, 6)), indices=C('u2', (2, 6), [i * 7 % 4 for i in range(12)], blob=True),
    lut=C(d, (1, 1, 4, 2), noise(6, 8), blob=True), vector_axis=0), opset='CoreML8')
constant('sparse_new', lambda p, d: p.op('constexpr_sparse_to_dense', (d, (4, 6)), nonzero_data=C(d, (12,), noise(1, 12), blob=True),
                                        mask=C('u1', (4, 6), [i % 2 for i in range(24)], blob=True)), opset='CoreML8')

# Control flow, lists and states
case('cond', TWO, lambda p, d, x, y: p.op('cond', [(d, (2, 3))], pred=p.op('greater', ('bool', ()), x=p.op(
    'reduce_sum', (d, ()), x=x, axes=[0, 1], keep_dims=False), y=C(d, (), [0.])),
    blocks=[p.block([], lambda: p.op('add', (d, (2, 3)), x=x, y=y)), p.block([], lambda: p.op('sub', (d, (2, 3)), x=x, y=y))]))


def loop(p, d, x, y):
    state = [('i32', ()), (d, (2, 3))]
    return p.op('while_loop', state, loop_vars=[p.const(0), x], blocks=[
        p.block(state, lambda i, a: p.op('less', ('bool', ()), x=i, y=5)),
        p.block(state, lambda i, a: [p.op('add', ('i32', ()), x=i, y=1), p.op('add', (d, (2, 3)), x=p.op('mul', (d, (2, 3)), x=a, y=C(d, (), [.5])), y=y)])])


case('while_loop', TWO, loop)


def lists(p, d, x, y):
    t = list_type(d, (3,), 4)
    ls = p.op('make_list', t, init_length=4, dynamic_length=False, elem_shape=[p.const(3)], dtype={'f32': 'fp32', 'f16': 'fp16'}[d])
    ls = p.op('list_scatter', t, ls=ls, indices=[0, 2], value=x)
    ls = p.op('list_write', t, ls=ls, index=1, value=p.op('list_read', (d, (3,)), ls=ls, index=2))
    return p.op('list_gather', (d, (3, 3)), ls=ls, indices=[2, 1, 0]), p.op('list_length', ('i32', ()), ls=ls)


case('lists', TWO, lists)


def stateful(p, d, x, st):
    y = p.op('add', ('f16', (2, 3)), x=p.op('read_state', ('f16', (2, 3)), input=st), y=x)
    p._emit({'type': 'write_state', 'inputs': {'input': p.arg(st), 'data': p.arg(y)}, 'outputs': [],
             'attributes': {'name': p.value(C('str', (), ['w']))}})
    return y


case('state', {'x': ('f16', (2, 3))}, stateful, opset='CoreML8', floats=False, states={'st': ('f16', (2, 3))})

if __name__ == '__main__':
    build(sys.argv[1], *sys.argv[2:3])
