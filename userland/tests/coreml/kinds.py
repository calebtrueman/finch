#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# Writes little neural networks of a layer or two each, and models of the simple kinds, with
# inputs for them:  kinds.py <folder> [filter]
import os
import random
import sys
from milwriter import noise, save

folder, only = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else ''
os.makedirs(folder, exist_ok=True)


def array(shape, dtype='FLOAT32'):
    return {'multiArrayType': {'shape': list(shape), 'dataType': dtype}}


KIND = {'FLOAT32': 'f32', 'DOUBLE': 'f64', 'INT32': 'i32', 'FLOAT16': 'f16'}


def count(shape):
    n = 1
    for d in shape:
        n *= d
    return n


def write(name, model, inputs):
    name = 'nn_' + (name[3:] if name.startswith('nn_') else name)      # (apart from ops.py's)
    if only not in name:
        return
    save(folder, name, model)
    with open(os.path.join(folder, name + '.in'), 'w') as f:
        for n, kind, sizes, values in inputs:
            f.write(' '.join([n, kind, *map(str, sizes), ':', *map(str, values)]) + '\n')


def network(name, layers, inputs, outputs=('y',), exact=True, version=4, seed=1, declared=()):
    """inputs: name -> shape, or (shape, values), or ('image', w, h, color)"""
    if not exact:
        names = [name + '_r5']
    else:
        names = [name]
    for n in names:
        descriptions, values = [], []
        for i, (k, s) in enumerate(inputs.items()):
            given = None
            if s[0] == 'image':
                descriptions.append({'name': k, 'type': {'imageType': {'width': s[1], 'height': s[2], 'colorSpace': s[3]}}})
                values.append((k, 'gray' if s[3] == 'GRAYSCALE' else 'bgra', s[1:3], []))
                continue
            if s and isinstance(s[0], (tuple, list)):
                s, given = s
            descriptions.append({'name': k, 'type': array(s)})
            values.append((k, 'f32', s, given if given is not None else noise(seed + i, count(s), 2)))
        net = {'layers': layers}
        if exact:
            net['arrayInputShapeMapping'] = 'EXACT_ARRAY_MAPPING'
            net['imageInputShapeMapping'] = 'RANK4_IMAGE_MAPPING'
        write(n, {'specificationVersion': version, 'description': {'input': descriptions,
              'output': [{'name': o, 'type': array(declared)} for o in outputs]}, 'neuralNetwork': net}, values)


def w(seed, n, scale=1.0):
    return {'floatValue': noise(seed, n, scale)}


def one(name, params, inputs=None, kind=None, outputs=('y',), both=False, more=()):
    kind = kind or name
    inputs = inputs if inputs is not None else {'x': (1, 3, 4, 5)}
    layer = {'name': 'l', 'input': [*inputs, *more], 'output': list(outputs), kind: params}
    network(name, [layer], inputs, outputs)
    if both:
        flat = {}
        for k, s in inputs.items():
            given = s[0] if isinstance(s[0], tuple) else s
            shorter = given[1:] if len(given) == 4 else given
            flat[k] = s if s[0] == 'image' else (shorter, s[1]) if given is not s else shorter
        network(name, [layer], flat, outputs, exact=False)


same, valid = {'same': {}}, {'valid': {'paddingAmounts': {'borderAmounts': [{}, {}]}}}
padded = {'valid': {'paddingAmounts': {'borderAmounts': [{'startEdgeSize': 1, 'endEdgeSize': 0}, {'startEdgeSize': 2, 'endEdgeSize': 1}]}}}
conv = {'outputChannels': 4, 'kernelChannels': 3, 'kernelSize': [3, 3], 'weights': w(1, 108), 'hasBias': True, 'bias': w(2, 4)}
one('convolution', {**conv, **valid}, both=True)
one('convolution_same', {**conv, **same, 'stride': [2, 2]}, kind='convolution', both=True)
one('convolution_padded', {**conv, **padded, 'dilationFactor': [1, 2]}, {'x': (1, 3, 6, 7)}, kind='convolution')
one('convolution_topleft', {**conv, 'same': {'asymmetryMode': 'TOP_LEFT_HEAVY'}, 'stride': [2, 2]}, {'x': (1, 3, 6, 6)}, kind='convolution')
one('convolution_groups', {**valid, 'outputChannels': 6, 'kernelChannels': 1, 'nGroups': 3, 'kernelSize': [2, 2], 'weights': w(3, 24)}, kind='convolution')
one('deconvolution', {**valid, 'outputChannels': 4, 'kernelChannels': 3, 'kernelSize': [3, 3], 'stride': [2, 2], 'isDeconvolution': True, 'weights': w(4, 108)},
    kind='convolution', both=True)
one('deconvolution_same', {**same, 'outputChannels': 4, 'kernelChannels': 3, 'kernelSize': [4, 4], 'stride': [2, 2], 'isDeconvolution': True, 'weights': w(4, 192),
                           'hasBias': True, 'bias': w(5, 4)}, kind='convolution')
one('deconvolution_groups', {**valid, 'outputChannels': 6, 'kernelChannels': 3, 'nGroups': 3, 'kernelSize': [2, 2], 'stride': [2, 2], 'isDeconvolution': True,
                             'weights': w(4, 24)}, kind='convolution')
r = random.Random(5)
one('convolution_linear8', {**valid, 'outputChannels': 4, 'kernelChannels': 3, 'kernelSize': [2, 2], 'weights': {
    'rawValue': bytes(r.randrange(256) for _ in range(48)), 'quantization': {'numberOfBits': 8, 'linearQuantization': {'scale': [.01, .02, .03, .04], 'bias': [-1, -2, -3, -4]}}}},
    kind='convolution')
one('convolution_table3', {**valid, 'outputChannels': 4, 'kernelChannels': 3, 'kernelSize': [2, 2], 'weights': {
    'rawValue': bytes(r.randrange(256) for _ in range(18)), 'quantization': {'numberOfBits': 3, 'lookupTableQuantization': {'floatValue': [-2, -1, -.5, 0, .25, .5, 1, 2]}}}},
    kind='convolution')
one('convolution3d', {'outputChannels': 2, 'inputChannels': 3, 'nGroups': 1, 'kernelDepth': 2, 'kernelHeight': 2, 'kernelWidth': 2, 'strideDepth': 1, 'strideHeight': 1,
                      'strideWidth': 2, 'dilationDepth': 1, 'dilationHeight': 1, 'dilationWidth': 1, 'hasBias': True, 'paddingType': 'VALID', 'weights': w(6, 48),
                      'bias': w(7, 2)}, {'x': (1, 3, 3, 4, 5)})
for t in ('MAX', 'AVERAGE', 'L2'):
    for n, p in (('valid', valid), ('same', same), ('last', {'includeLastPixel': {'paddingAmounts': [1, 1]}}), ('padded', padded)):
        if t == 'L2' and n in ('last', 'padded', 'same'):
            continue
        one('pooling_%s_%s' % (t.lower(), n), {'type': t, 'kernelSize': [3, 3], 'stride': [2, 2], **p}, {'x': (1, 3, 7, 8)}, kind='pooling', both=n == 'valid')
    one('pooling_%s_global' % t.lower(), {'type': t, 'globalPooling': True, **valid}, kind='pooling', both=True)
one('pooling_excluded', {'type': 'AVERAGE', 'kernelSize': [3, 3], 'stride': [2, 2], 'avgPoolExcludePadding': True, **padded}, {'x': (1, 3, 7, 8)}, kind='pooling')
for t in ('MAX', 'AVERAGE'):
    one('pooling3d_' + t.lower(), {'type': t, 'kernelDepth': 2, 'kernelHeight': 2, 'kernelWidth': 2, 'strideDepth': 1, 'strideHeight': 2, 'strideWidth': 2,
                                   'paddingType': 'VALID'}, {'x': (1, 2, 3, 4, 5)}, kind='pooling3d')
    one('globalPooling3d_' + t.lower(), {'type': t}, {'x': (1, 2, 3, 4, 5)}, kind='globalPooling3d')
for a, p in {'linear': {'alpha': 2, 'beta': 1}, 'ReLU': {}, 'leakyReLU': {'alpha': .3}, 'thresholdedReLU': {'alpha': .7}, 'PReLU': {'alpha': w(1, 3)}, 'tanh': {},
             'scaledTanh': {'alpha': 2, 'beta': .5}, 'sigmoid': {}, 'sigmoidHard': {'alpha': .3, 'beta': .4}, 'ELU': {'alpha': .8}, 'softsign': {}, 'softplus': {},
             'parametricSoftplus': {'alpha': {'floatValue': [.5, 1, 1.5]}, 'beta': {'floatValue': [1, 2, .5]}}}.items():
    one('activation_' + a, {a: p}, kind='activation', both=a == 'PReLU')
ip = {'inputChannels': 6, 'outputChannels': 4, 'weights': w(1, 24), 'hasBias': True, 'bias': w(2, 4)}
one('innerProduct_1', ip, {'x': (6,)}, kind='innerProduct', both=True)
one('innerProduct_2', ip, {'x': (3, 6)}, kind='innerProduct')
one('innerProduct_3', ip, {'x': (2, 3, 6)}, kind='innerProduct')
one('innerProduct_4', ip, {'x': (2, 6, 1, 1)}, kind='innerProduct')
one('embedding', {'inputDim': 5, 'outputChannels': 3, 'weights': w(1, 15), 'hasBias': True, 'bias': w(2, 3)}, {'x': ((4, 1, 1, 1), [0, 3, 4, 1])})
one('embeddingND', {'vocabSize': 5, 'embeddingSize': 3, 'weights': w(1, 15)}, {'x': ((2, 2, 1), [0, 3, 4, 1])})
bn = {'channels': 3, 'gamma': w(1, 3), 'beta': w(2, 3), 'mean': w(3, 3), 'variance': {'floatValue': [.5, 1, 2]}, 'epsilon': 1e-5}
one('batchnorm', bn, both=True)
one('batchnorm_instance', {'channels': 3, 'computeMeanVar': True, 'instanceNormalization': True, 'gamma': w(1, 3), 'beta': w(2, 3), 'epsilon': 1e-5}, kind='batchnorm')
one('mvn', {}, both=True)
one('mvn_all', {'acrossChannels': True, 'normalizeVariance': True, 'epsilon': 1e-3}, kind='mvn')
one('mvn_each', {'normalizeVariance': True, 'epsilon': 1e-3}, kind='mvn')
one('l2normalize', {'epsilon': 1e-4}, both=True)
one('softmax', {}, both=True)
network('softmax_1', [{'name': 'l', 'input': ['x'], 'output': ['y'], 'softmax': {}}], {'x': (5,)}, exact=False)
one('softmax_5', {}, {'x': (2, 1, 3, 2, 2)}, kind='softmax')
one('softmax_3', {}, {'x': (2, 3, 5)}, kind='softmax')
one('softmaxND', {'axis': 1})
one('lrn', {'alpha': 1e-1, 'beta': .75, 'localSize': 3, 'k': 2}, both=True)
one('crop', {'cropAmounts': padded['valid']['paddingAmounts']}, both=True)
network('crop_like', [{'name': 'l', 'input': ['x', 'z'], 'output': ['y'], 'crop': {'offset': [1, 2]}}], {'x': (3, 4, 5), 'z': (3, 2, 2)}, exact=False)
one('padding', {'constant': {'value': 1.5}, 'paddingAmounts': padded['valid']['paddingAmounts']}, both=True)
one('padding_reflect', {'reflection': {}, 'paddingAmounts': padded['valid']['paddingAmounts']}, kind='padding')
one('padding_replicate', {'replication': {}, 'paddingAmounts': padded['valid']['paddingAmounts']}, kind='padding')
one('upsample', {'scalingFactor': [2, 3]}, both=True)
one('upsample_bilinear', {'scalingFactor': [2, 3], 'mode': 'BILINEAR'}, kind='upsample')
for m in ('STRICT_ALIGN_ENDPOINTS_MODE', 'ALIGN_ENDPOINTS_MODE', 'UPSAMPLE_MODE', 'ROI_ALIGN_MODE'):
    one('resizeBilinear_' + m[:5].lower(), {'targetSize': [6, 3], 'mode': {'samplingMethod': m}}, kind='resizeBilinear')
for i, t in enumerate(('SQRT', 'RSQRT', 'INVERSE', 'POWER', 'EXP', 'LOG', 'ABS', 'THRESHOLD')):
    one('unary_' + t.lower(), {'type': t, 'alpha': 1.5, 'epsilon': 1e-3, 'shift': .5, 'scale': 2},
        {'x': ((1, 3, 2, 2), [abs(v) + .1 for v in noise(i, 12)])}, kind='unary', both=i == 0)
two = {'x': (1, 3, 4, 5), 'z': (1, 3, 4, 5)}
for k in ('add', 'multiply', 'average', 'max', 'min'):
    one(k, {}, two, both=True)
    one(k + '_channel', {}, {'x': (1, 3, 4, 5), 'z': (1, 3, 1, 1)}, kind=k)
one('add_alpha', {'alpha': 1.5}, kind='add')
one('multiply_alpha', {'alpha': 1.5}, kind='multiply')
one('scale', {'shapeScale': [3], 'scale': w(1, 3), 'hasBias': True, 'shapeBias': [1], 'bias': w(2, 1)}, both=True)
one('scale_full', {'shapeScale': [3, 4, 5], 'scale': w(1, 60)}, kind='scale')
one('bias', {'shape': [1, 4, 5], 'bias': w(1, 20)}, both=True)
one('dot', {}, two)
network('dot', [{'name': 'l', 'input': ['x', 'z'], 'output': ['y'], 'dot': {}}], {'x': (5,), 'z': (5,)}, exact=False)
one('dot_cosine', {'cosineSimilarity': True}, two, kind='dot')
for m in ('SUM', 'AVG', 'PROD', 'LOGSUM', 'SUMSQUARE', 'L1', 'L2', 'MAX', 'MIN'):
    for a in ('CHW', 'HW', 'C', 'H', 'W'):
        one('reduce_%s_%s' % (m.lower(), a), {'mode': m, 'epsilon': 1e-3, 'axis': a}, {'x': ((1, 3, 2, 4), [abs(v) + .2 for v in noise(9, 24)])}, kind='reduce', both=m == 'SUM')
for a in 'CHW':
    one('reduce_argmax_' + a, {'mode': 'ARGMAX', 'axis': a}, kind='reduce')
network('loadConstant', [{'name': 'c', 'output': ['k'], 'loadConstant': {'shape': [3, 4, 5], 'data': w(1, 60)}},
                         {'name': 'a', 'input': ['x', 'k'], 'output': ['y'], 'add': {}}], {'x': (3, 4, 5)}, exact=False)
network('loadConstantND', [{'name': 'c', 'output': ['k'], 'loadConstantND': {'shape': [2, 3], 'data': w(1, 6)}},
                           {'name': 'a', 'input': ['x', 'k'], 'output': ['y'], 'addBroadcastable': {}}], {'x': (2, 3)})
one('reshape', {'targetShape': [6, 5, 2]}, {'x': (1, 1, 3, 4, 5)})
network('reshape', [{'name': 'l', 'input': ['x'], 'output': ['y'], 'reshape': {'targetShape': [6, 5, 2]}}], {'x': (3, 4, 5)}, exact=False)
one('reshape_last', {'targetShape': [6, 5, 2], 'mode': 'CHANNEL_LAST'}, {'x': (1, 1, 3, 4, 5)}, kind='reshape')
one('flatten', {}, both=True)
one('flatten_last', {'mode': 'CHANNEL_LAST'}, kind='flatten', both=True)
network('permute', [{'name': 'l', 'input': ['x'], 'output': ['y'], 'permute': {'axis': [0, 3, 1, 2]}}], {'x': (3, 4, 5)}, exact=False)
network('permute_seq', [{'name': 'l', 'input': ['x'], 'output': ['y'], 'permute': {'axis': [3, 1, 2, 0]}}], {'x': (3, 4, 5)}, exact=False)
one('transpose', {'axes': [0, 2, 3, 1]})
one('concat', {}, {'x': (1, 3, 4, 5), 'z': (1, 2, 4, 5)}, both=True)
one('concat_seq', {'sequenceConcat': True}, {'x': (2, 1, 3, 1, 1), 'z': (1, 1, 3, 1, 1)}, kind='concat')
one('concatND', {'axis': -1}, two)
one('stack', {'axis': 1}, two)
one('split', {'nOutputs': 2}, {'x': (1, 4, 2, 3)}, outputs=('y', 'z'), both=True)
one('splitND', {'axis': 3, 'splitSizes': [2, 3]}, outputs=('y', 'z'))
one('sequenceRepeat', {'nRepetitions': 3}, {'x': (2, 1, 3, 2, 1)})
one('reorganizeData_s2d', {'mode': 'SPACE_TO_DEPTH', 'blockSize': 2}, {'x': (1, 3, 4, 6)}, kind='reorganizeData', both=True)
one('reorganizeData_d2s', {'mode': 'DEPTH_TO_SPACE', 'blockSize': 2}, {'x': (1, 12, 2, 3)}, kind='reorganizeData')
one('reorganizeData_shuffle', {'mode': 'PIXEL_SHUFFLE', 'blockSize': 2}, {'x': (1, 12, 2, 3)}, kind='reorganizeData')
one('slice', {'startIndex': 1, 'endIndex': -1, 'stride': 1, 'axis': 'WIDTH_AXIS'}, both=True)
one('slice_stride', {'startIndex': 0, 'endIndex': 4, 'stride': 2, 'axis': 'HEIGHT_AXIS'}, kind='slice')

# Recurrent layers over sequences: [sequence, batch, channels, 1, 1]
seq = {'x': (4, 1, 3, 1, 1), 'h0': (1, 1, 2, 1, 1)}
cells = {**seq, 'c0': (1, 1, 2, 1, 1)}
both_ways = {**cells, 'h1': (1, 1, 2, 1, 1), 'c1': (1, 1, 2, 1, 1)}
sigmoid, tanh = {'sigmoid': {}}, {'tanh': {}}
for reverse in (False, True):
    for every in (False, True):
        s = ('_reverse' if reverse else '') + ('_every' if every else '')
        one('simpleRecurrent' + s, {'inputVectorSize': 3, 'outputVectorSize': 2, 'activation': tanh, 'sequenceOutput': every, 'hasBiasVector': True, 'weightMatrix': w(1, 6),
                                    'recursionMatrix': w(2, 4), 'biasVector': w(3, 2), 'reverseInput': reverse}, seq, kind='simpleRecurrent', outputs=('y', 'h'),)
        gates = {}
        for i, g in enumerate(('update', 'reset', 'output')):
            gates.update({g + 'GateWeightMatrix': w(10 + i, 6), g + 'GateRecursionMatrix': w(20 + i, 4), g + 'GateBiasVector': w(30 + i, 2)})
        one('gru' + s, {'inputVectorSize': 3, 'outputVectorSize': 2, 'activations': [sigmoid, tanh], 'hasBiasVectors': True, 'sequenceOutput': every, **gates,
                        'reverseInput': reverse}, seq, kind='gru', outputs=('y', 'h'))


def lstm(seed, peephole=True):
    out = {}
    for i, g in enumerate(('inputGate', 'forgetGate', 'blockInput', 'outputGate')):
        out.update({g + 'WeightMatrix': w(seed + i, 6), g + 'RecursionMatrix': w(seed + 10 + i, 4), g + 'BiasVector': w(seed + 20 + i, 2)})
        if g != 'blockInput' and peephole:
            out[g + 'PeepholeVector'] = w(seed + 30 + i, 2)
    return out


for name, p in {'': {}, '_every': {'sequenceOutput': True}, '_peephole': {'sequenceOutput': True, 'hasPeepholeVectors': True}, '_forget': {'forgetBias': True}, '_forget_only': {'forgetBias': True, 'hasBiasVectors': False},
                '_clip': {'sequenceOutput': True, 'cellClipThreshold': .3}}.items():
    base = {'inputVectorSize': 3, 'outputVectorSize': 2}
    params = {'hasBiasVectors': True, 'cellClipThreshold': 50000, **p}
    weights = lstm(1, 'hasPeepholeVectors' in p)
    one('lstm' + name, {**base, 'activations': [sigmoid, tanh, tanh], 'params': params, 'weightParams': weights}, cells, kind='uniDirectionalLSTM', outputs=('y', 'h', 'c'))
    one('lstm_reverse' + name, {**base, 'activations': [sigmoid, tanh, tanh], 'params': params, 'weightParams': weights, 'reverseInput': True}, cells, kind='uniDirectionalLSTM',
        outputs=('y', 'h', 'c'))
    one('lstm_both' + name, {**base, 'activationsForwardLSTM': [sigmoid, tanh, tanh], 'activationsBackwardLSTM': [sigmoid, tanh, tanh], 'params': params,
                             'weightParams': [weights, lstm(41, 'hasPeepholeVectors' in p)]}, both_ways, kind='biDirectionalLSTM', outputs=('y', 'h', 'c', 'i', 'd'))

one('clip', {'minVal': -.5, 'maxVal': .7})
one('clampedReLU', {'alpha': .3, 'beta': 1})
for m in ('EXACT', 'TANH_APPROXIMATION', 'SIGMOID_APPROXIMATION'):
    one('gelu_' + m[:4].lower(), {'mode': m}, kind='gelu')
for k in ('ceil', 'floor', 'sign', 'round', 'exp2', 'sin', 'cos', 'tan', 'atan', 'sinh', 'cosh', 'tanh', 'erf', 'asinh', 'logicalNot', 'getShape'):
    one(k, {})
for k in ('asin', 'acos', 'atanh'):
    one(k, {}, {'x': ((2, 3), [-.9, -.3, 0, .2, .5, .95])})
one('acosh', {}, {'x': ((4,), [1, 1.5, 2, 10])})
one('whereNonZero', {}, {'x': ((2, 3), [0, 1, 0, 2, 0, 3])})
small = {'x': ((2, 3), [1, -2, 3, 0, 5, -6]), 'z': ((3,), [1, 2, -4])}
for k in ('equal', 'notEqual', 'lessThan', 'lessEqual', 'greaterThan', 'greaterEqual'):
    one(k, {}, small)
    one(k + '_alpha', {'alpha': 1}, {'x': small['x']}, kind=k)
for k in ('logicalOr', 'logicalXor', 'logicalAnd', 'modBroadcastable', 'minBroadcastable', 'maxBroadcastable', 'addBroadcastable', 'divideBroadcastable', 'floorDivBroadcastable',
          'multiplyBroadcastable', 'subtractBroadcastable'):
    one(k, {}, small)
one('powBroadcastable', {}, {'x': ((2, 3), [1, 2, 3, .5, 5, 6]), 'z': ((3,), [1, 2, -1])})
one('tile', {'reps': [2, 1, 1, 2]})
one('gather', {'axis': 1}, {'x': (2, 4), 'i': ((3,), [3, 0, -1])})
one('gatherND', {}, {'x': (2, 4), 'i': ((2, 2), [1, 3, 0, 0])})
one('gatherAlongAxis', {'axis': 1}, {'x': (2, 4), 'i': ((2, 2), [1, 3, 0, 0])})
one('scatter', {'axis': 0, 'mode': 'SCATTER_ADD'}, {'x': (3, 2), 'i': ((2,), [2, 0]), 'u': (2, 2)})
one('scatterND', {'mode': 'SCATTER_UPDATE'}, {'x': (3, 2), 'i': ((2, 1), [2, 0]), 'u': (2, 2)})
one('scatterAlongAxis', {'axis': 0, 'mode': 'SCATTER_MAX'}, {'x': (3, 2), 'i': ((1, 2), [2, 0]), 'u': (1, 2)})
one('reverse', {'reverseDim': [False, True, False, True]})
one('reverseSeq', {'batchAxis': 0, 'sequenceAxis': 1}, {'x': (2, 4, 2), 'n': ((2,), [3, 2])})
one('sliceStatic', {'beginIds': [0, 1, 0, 4], 'endIds': [1, 3, 9, 0], 'strides': [1, 1, 2, -2], 'beginMasks': [False] * 4, 'endMasks': [False, False, True, False]})
one('sliceDynamic', {'strides': [1, 2], 'beginMasks': [False, False], 'endMasks': [False, False]}, {'x': (4, 5), 'b': ((2,), [1, 0]), 'e': ((2,), [3, 5])})
one('sliceBySize', {'size': 2, 'axis': 1}, {'x': (2, 5), 'b': ((1,), [2])})
one('slidingWindows', {'axis': 1, 'windowSize': 3, 'step': 2}, {'x': (2, 7)})
one('topK', {'axis': -1, 'K': 2}, {'x': (3, 5)}, outputs=('y', 'i'))
one('topK_bottom', {'axis': 0, 'K': 2, 'useBottomK': True}, {'x': (3, 5)}, kind='topK', outputs=('y', 'i'))
one('argMax', {'axis': 1, 'removeDim': True}, {'x': (3, 5)})
one('argMin', {'axis': 1}, {'x': (3, 5)})
one('argSort', {'axis': 1, 'descending': True}, {'x': (3, 5)})
one('batchedMatmul', {'transposeB': True}, {'x': (2, 3, 4), 'z': (2, 5, 4)})
one('batchedMatmul_weights', {'weightMatrixFirstDimension': 4, 'weightMatrixSecondDimension': 2, 'weights': w(1, 8), 'hasBias': True, 'bias': w(2, 2)}, {'x': (2, 3, 4)}, kind='batchedMatmul')
one('fillLike', {'value': 2.5})
one('broadcastToStatic', {'targetShape': [2, 3, 4]}, {'x': (3, 1)})
one('broadcastToLike', {}, {'x': (3, 1), 'z': (2, 3, 4)})
one('squeeze', {'axes': [0, 2]}, {'x': (1, 3, 1, 5)})
one('squeeze_all', {'squeezeAll': True}, {'x': (1, 3, 1, 5)}, kind='squeeze')
one('expandDims', {'axes': [0, -1]}, {'x': (3, 5)})
one('flattenTo2D', {'axis': 2})
one('reshapeLike', {}, {'x': (3, 4), 'z': (2, 6)})
one('reshapeStatic', {'targetShape': [5, -1]})
network('rankPreservingReshape', [{'name': 'l', 'input': ['x'], 'output': ['y'], 'inputTensor': [{'rank': 4, 'dimValue': [1, 3, 4, 5]}],
        'outputTensor': [{'rank': 4, 'dimValue': [1, 3, 2, 10]}], 'rankPreservingReshape': {'targetShape': [0, -1, 2, 10]}}], {'x': (1, 3, 4, 5)})
one('reshapeDynamic', {}, {'x': (3, 4), 's': ((3,), [2, 2, 3])})
one('constantPad', {'value': 7, 'padAmounts': [1, 0, 2, 1]}, {'x': (2, 3)})
one('constantPad_size', {'value': 7, 'padAmounts': [4, 0, 0, 5], 'padToGivenOutputSizeMode': True}, {'x': (2, 3)}, kind='constantPad')
for k in ('L1', 'L2', 'Max', 'Min', 'Sum', 'Prod', 'Mean', 'LogSum', 'SumSquare', 'LogSumExp'):
    v = {'x': ((2, 3, 4), [abs(v) + .1 for v in noise(3, 24)])}
    one('reduce' + k, {'axes': [1, -1], 'keepDims': False}, v)
    one('reduce' + k + '_all', {'reduceAll': True}, v, kind='reduce' + k)
one('matrixBandPart', {'numLower': 1, 'numUpper': 0}, {'x': (4, 4)})
one('lowerTriangular', {'k': 1}, {'x': (4, 4)})
one('upperTriangular', {'k': -1}, {'x': (4, 4)})
one('whereBroadcastable', {}, {'c': ((3,), [1, 0, 2]), 'x': (2, 3), 'z': (2, 3)})
one('layerNormalization', {'normalizedShape': [4, 5], 'eps': 1e-3, 'gamma': w(1, 20), 'beta': w(2, 20)})
one('oneHot', {'oneHotVectorSize': 4, 'axis': -1, 'onValue': 2, 'offValue': -1}, {'x': ((3,), [1, 3, 0])})
one('cumSum', {'axis': 1, 'excludeFinalSum': True, 'reverse': True}, {'x': (2, 5)})
network('rangeStatic', [{'name': 'r', 'output': ['r'], 'rangeStatic': {'startValue': 1, 'endValue': 6, 'stepSizeValue': 1}},
                        {'name': 'a', 'input': ['x', 'r'], 'output': ['y'], 'addBroadcastable': {}}], {'x': (5,)})
network('fillStatic', [{'name': 'r', 'output': ['r'], 'fillStatic': {'value': 3, 'targetShape': [2, 5]}},
                       {'name': 'a', 'input': ['x', 'r'], 'output': ['y'], 'addBroadcastable': {}}], {'x': (5,)})
one('NonMaximumSuppression', {'iouThreshold': .4, 'scoreThreshold': .1, 'maxBoxes': 3}, {
    'b': ((1, 4, 4), [1, 1, 2, 2, 1.2, 1, 2, 2, 5, 5, 2, 2, 8, 8, 1, 1]), 's': ((1, 4, 1), [.9, .8, .7, .05])}, outputs=('y', 't', 'i', 'n'))

# What the description says about the output's shape
for i, (shape, declared) in enumerate((((3, 4, 5), (3, 4, 5)), ((3, 4, 5), (60,)), ((5,), (5,)), ((5,), (5, 1, 1)), ((3, 4, 5), (1, 3, 4, 5)))):
    layer = [{'name': 'l', 'input': ['x'], 'output': ['y'], 'activation': {'linear': {'alpha': 2}}}]
    network('declared_%d' % i, layer, {'x': shape}, exact=False, declared=declared)
    network('declared_v1_%d' % i, layer, {'x': shape}, exact=False, declared=declared, version=1)
    network('declared_not_%d' % i, layer, {'x': shape}, exact=False, version=1)

# Images
for color in ('RGB', 'BGR', 'GRAYSCALE'):
    c = 1 if color == 'GRAYSCALE' else 3
    layer = [{'name': 'l', 'input': ['x'], 'output': ['y'], 'activation': {'linear': {'alpha': .5}}}]
    network('image_' + color.lower(), layer, {'x': ('image', 4, 3, color)}, exact=True)
    network('image_' + color.lower(), layer, {'x': ('image', 4, 3, color)}, exact=False)
    scaler = {'channelScale': .01} if c == 1 else {'channelScale': .01, 'redBias': .1, 'greenBias': .2, 'blueBias': .3}
    if c == 1:
        scaler['grayBias'] = .4
    write('image_scaled_' + color.lower(), {'specificationVersion': 1, 'description': {
        'input': [{'name': 'x', 'type': {'imageType': {'width': 4, 'height': 3, 'colorSpace': color}}}],
        'output': [{'name': 'y', 'type': {'imageType': {'width': 4, 'height': 3, 'colorSpace': color}}}, {'name': 'z', 'type': array((c, 3, 4), 'DOUBLE')}]},
        'neuralNetwork': {'layers': [{'name': 'a', 'input': ['x'], 'output': ['z'], 'activation': {'linear': {'alpha': 1}}},
                                     {'name': 'l', 'input': ['z'], 'output': ['y'], 'activation': {'linear': {'alpha': 77.7, 'beta': -5}}}],
                          'preprocessing': [{'featureName': 'x', 'scaler': scaler}]}}, [('x', 'gray' if c == 1 else 'bgra', (4, 3), [])])

# Classifiers and regressors
labels = {'s': {'stringClassLabels': {'vector': ['cat', 'dog', 'eel']}}, 'i': {'int64ClassLabels': {'vector': [7, 3, 5]}}}
types = {'s': ('stringType', 'stringKeyType'), 'i': ('int64Type', 'int64KeyType')}
feature = {'name': 'x', 'type': array((3,), 'DOUBLE')}


def few(kind, n):
    return {k: {'vector': v['vector'][:n]} for k, v in labels[kind].items()}


def classifier(kind, inputs=(feature,), version=3, probabilities=True):
    out = [{'name': 'label', 'type': {types[kind][0]: {}}}]
    d = {'input': list(inputs), 'output': out, 'predictedFeatureName': 'label'}
    if probabilities:
        out.append({'name': 'p', 'type': {'dictionaryType': {types[kind][1]: {}}}})
        d['predictedProbabilitiesName'] = 'p'
    return {'specificationVersion': version, 'description': d}


def regressor(inputs=(feature,), out=None, version=3):
    return {'specificationVersion': version, 'description': {'input': list(inputs), 'output': [{'name': 'y', 'type': out or {'doubleType': {}}}], 'predictedFeatureName': 'y'}}


x3 = [('x', 'f64', (3,), [.5, -1.2, 2])]
for kind in 'si':
    write('nn_classifier_' + kind, {**classifier(kind), 'neuralNetworkClassifier': {
        'layers': [{'name': 'ip', 'input': ['x'], 'output': ['h'], 'innerProduct': {'inputChannels': 3, 'outputChannels': 3, 'weights': w(1, 9)}},
                   {'name': 'sm', 'input': ['h'], 'output': ['p'], 'softmax': {}}], **labels[kind]}}, x3)
    for t in ('Logit',):
        for e, n in (('ReferenceClass', 2), ('OneVsRest', 3)):
            write('glm_classifier_%s_%s_%s' % (kind, t.lower(), e[:3].lower()), {**classifier(kind), 'glmClassifier': {
                'weights': [{'value': noise(i, 3)} for i in range(n)], 'offset': noise(9, n), 'postEvaluationTransform': t, 'classEncoding': e, **labels[kind]}}, x3)
for t in ('Logit', 'Probit'):
    write('glm_binary_' + t.lower(), {**classifier('s'), 'glmClassifier': {'weights': [{'value': noise(4, 3)}], 'offset': [.3], 'postEvaluationTransform': t, **few('s', 2)}}, x3)
    write('glm_regressor_' + t.lower(), {**regressor(), 'glmRegressor': {'weights': [{'value': noise(4, 3)}], 'offset': [.3], 'postEvaluationTransform': t}}, x3)
write('glm_regressor', {**regressor(), 'glmRegressor': {'weights': [{'value': noise(4, 3)}], 'offset': [.3]}}, x3)
write('nn_regressor', {**regressor(), 'neuralNetworkRegressor': {'layers': [
    {'name': 'ip', 'input': ['x'], 'output': ['y'], 'innerProduct': {'inputChannels': 3, 'outputChannels': 1, 'weights': w(1, 3)}}]}}, x3)


def trees(dims, leaves):
    nodes = []
    for t in range(3):
        for i, (f, v, how, yes, no) in enumerate(((0, .5, 'LessThanEqual', 1, 2), (1, -1.0, 'GreaterThan', 3, 4), (2, 2.0, 'LessThan', 5, 6))):
            nodes.append({'treeId': t, 'nodeId': i, 'nodeBehavior': 'BranchOnValue' + how, 'branchFeatureIndex': (f + t) % 3, 'branchFeatureValue': v, 'trueChildNodeId': yes,
                          'falseChildNodeId': no, 'missingValueTracksTrueChild': t == 1})
        for i in range(3, 7):
            nodes.append({'treeId': t, 'nodeId': i, 'nodeBehavior': 'LeafNode', 'evaluationInfo': [
                {'evaluationIndex': d, 'evaluationValue': v} for d, v in enumerate(noise(t * 10 + i, leaves))]})
    return {'nodes': nodes, 'numPredictionDimensions': dims, 'basePredictionValue': noise(99, dims)}


for i, values in enumerate(([.5, -1.2, 2], [.6, 3, 1], ['nan', 0, 'nan'])):
    x = [('x', 'f64', (3,), values)]
    write('trees_regressor_%d' % i, {**regressor(), 'treeEnsembleRegressor': {'treeEnsemble': trees(1, 1)}}, x)
    write('trees_logistic_%d' % i, {**regressor(), 'treeEnsembleRegressor': {'treeEnsemble': trees(1, 1), 'postEvaluationTransform': 'Regression_Logistic'}}, x)
    write('trees_softmax_%d' % i, {**classifier('s'), 'treeEnsembleClassifier': {'treeEnsemble': trees(3, 3), 'postEvaluationTransform': 'Classification_SoftMax', **labels['s']}}, x)
    write('trees_plain_%d' % i, {**classifier('s'), 'treeEnsembleClassifier': {'treeEnsemble': trees(3, 3), **labels['s']}}, x)
    write('trees_zero_%d' % i, {**classifier('i'), 'treeEnsembleClassifier': {
        'treeEnsemble': trees(2, 2), 'postEvaluationTransform': 'Classification_SoftMaxWithZeroClassReference', **few('i', 2)}}, x)
    write('trees_binary_%d' % i, {**classifier('s'), 'treeEnsembleClassifier': {'treeEnsemble': trees(1, 1), 'postEvaluationTransform': 'Regression_Logistic', **few('s', 2)}}, x)
    write('trees_binary_plain_%d' % i, {**classifier('s'), 'treeEnsembleClassifier': {'treeEnsemble': trees(1, 1), **few('s', 2)}}, x)

kernels = {'linear': {'linearKernel': {}}, 'rbf': {'rbfKernel': {'gamma': .4}}, 'poly': {'polyKernel': {'degree': 3, 'c': .5, 'gamma': .7}}, 'sigmoid': {'sigmoidKernel': {'gamma': .3, 'c': .2}}}
for n, k in kernels.items():
    dense = {'denseSupportVectors': {'vectors': [{'values': noise(i, 3)} for i in range(6)]}}
    sparse = {'sparseSupportVectors': {'vectors': [{'nodes': [{'index': 1 + i % 3, 'value': 1.5 - i}]} for i in range(6)]}}
    write('svm_regressor_' + n, {**regressor(), 'supportVectorRegressor': {'kernel': k, **dense, 'coefficients': {'alpha': noise(8, 6)}, 'rho': .2}}, x3)
    write('svm_regressor_sparse_' + n, {**regressor(), 'supportVectorRegressor': {'kernel': k, **sparse, 'coefficients': {'alpha': noise(8, 6)}, 'rho': .2}}, x3)
    machine = {'kernel': k, 'numberOfSupportVectorsPerClass': [2, 2, 2], **dense, 'coefficients': [{'alpha': noise(8, 6)}, {'alpha': noise(9, 6)}], 'rho': noise(7, 3)}
    write('svm_classifier_' + n, {**classifier('s'), 'supportVectorClassifier': {**machine, 'probA': [-1, -2, -.5], 'probB': [.1, .2, 0], **labels['s']}}, x3)
    write('svm_votes_' + n, {**classifier('i', probabilities=False), 'supportVectorClassifier': {**machine, **labels['i']}}, x3)
    write('svm_binary_' + n, {**classifier('s'), 'supportVectorClassifier': {'kernel': k, 'numberOfSupportVectorsPerClass': [3, 3], **dense, 'coefficients': [
        {'alpha': noise(8, 6)}], 'rho': [.1], 'probA': [-1.5], 'probB': [.1], **few('s', 2)}}, x3)


def change(name, params, inputs, out, values, version=1):
    write(name, {'specificationVersion': version, 'description': {'input': [{'name': n, 'type': t} for n, t in inputs.items()], 'output': [{'name': 'y', 'type': out}]}, **params}, values)


d3, dbl, i64, txt = array((3,), 'DOUBLE'), {'doubleType': {}}, {'int64Type': {}}, {'stringType': {}}
change('scaler', {'scaler': {'shiftValue': [1, 2, 3], 'scaleValue': [2, 3, .5]}}, {'x': d3}, d3, x3)
change('scaler_one', {'scaler': {'shiftValue': [1], 'scaleValue': [2]}}, {'x': d3}, d3, x3)
change('scaler_number', {'scaler': {'shiftValue': [1], 'scaleValue': [2]}}, {'x': dbl}, dbl, [('x', 'double', (), [1.25])])
for n in ('LMax', 'L1', 'L2'):
    change('normalizer_' + n, {'normalizer': {'normType': n}}, {'x': d3}, d3, x3)
    change('normalizer_low_' + n, {'normalizer': {'normType': n}}, {'x': d3}, d3, [('x', 'f64', (3,), [.5, -4, 2])])
    change('normalizer_zero_' + n, {'normalizer': {'normType': n}}, {'x': d3}, d3, [('x', 'f64', (3,), [0, 0, 0])])
holes = [('x', 'f64', (3,), ['nan', 1, 'nan'])]
change('imputer', {'imputer': {'imputedDoubleValue': 9, 'replaceDoubleValue': float('nan')}}, {'x': d3}, d3, holes)
change('imputer_each', {'imputer': {'imputedDoubleArray': {'vector': [7, 8, 9]}, 'replaceDoubleValue': float('nan')}}, {'x': d3}, d3, holes)
change('imputer_number', {'imputer': {'imputedDoubleValue': 9, 'replaceDoubleValue': 1}}, {'x': dbl}, dbl, [('x', 'double', (), [1])])
change('imputer_one', {'imputer': {'imputedDoubleArray': {'vector': [7]}, 'replaceDoubleValue': 1}}, {'x': d3}, d3, holes)
change('imputer_value', {'imputer': {'imputedDoubleValue': 9, 'replaceDoubleValue': 1}}, {'x': d3}, d3, holes)
for n, v in (('hit', 'b'), ('miss', 'z')):
    for sparse in (False, True):
        out = {'dictionaryType': {'int64KeyType': {}}} if sparse else d3
        change('onehot_%s%s' % (n, '_sparse' if sparse else ''), {'oneHotEncoder': {'stringCategories': {'vector': ['a', 'b', 'c']}, 'outputSparse': sparse, 'handleUnknown': 'IgnoreUnknown'}},
               {'x': txt}, out, [('x', 'str', (), [v])])
    change('onehot_%s_strict' % n, {'oneHotEncoder': {'stringCategories': {'vector': ['a', 'b', 'c']}}}, {'x': txt}, d3, [('x', 'str', (), [v])])
    change('mapping_' + n, {'categoricalMapping': {'stringToInt64Map': {'map': {'a': 4, 'b': 5}}, 'int64Value': -1}}, {'x': txt}, i64, [('x', 'str', (), [v])])
    change('mapping_strict_' + n, {'categoricalMapping': {'stringToInt64Map': {'map': {'a': 4, 'b': 5}}}}, {'x': txt}, i64, [('x', 'str', (), [v])])
change('mapping_int', {'categoricalMapping': {'int64ToStringMap': {'map': {4: 'a', 5: 'b'}}, 'strValue': '?'}}, {'x': i64}, txt, [('x', 'int', (), [5])])
sparse = {'dictionaryType': {'int64KeyType': {}}}
change('dictvectorizer', {'dictVectorizer': {'stringToIndex': {'vector': ['a', 'c', 'b']}}}, {'x': {'dictionaryType': {'stringKeyType': {}}}}, sparse, [('x', 'sdict', (), ['b', 2.5, 'a', 4, 'c', 0])])
change('dictvectorizer_miss', {'dictVectorizer': {'int64ToIndex': {'vector': [1, 2, 3]}}}, {'x': {'dictionaryType': {'int64KeyType': {}}}}, sparse, [('x', 'idict', (), [3, 2.5, 8, 4])])
change('featurevectorizer', {'featureVectorizer': {'inputList': [{'inputColumn': 'b', 'inputDimensions': 1}, {'inputColumn': 'x', 'inputDimensions': 3}, {'inputColumn': 'c', 'inputDimensions': 1}]}},
       {'x': d3, 'b': dbl, 'c': i64}, array((5,), 'DOUBLE'), [*x3, ('b', 'double', (), [8.5]), ('c', 'int', (), [6])])
change('extractor', {'arrayFeatureExtractor': {'extractIndex': [2]}}, {'x': d3}, dbl, x3)
change('extractor_two', {'arrayFeatureExtractor': {'extractIndex': [2, 0]}}, {'x': d3}, array((2,), 'DOUBLE'), x3)
for per in (False, True):
    write('nms' + ('_class' if per else ''), {'specificationVersion': 3, 'description': {
        'input': [{'name': 'c', 'type': array((4, 2), 'DOUBLE')}, {'name': 'b', 'type': array((4, 4), 'DOUBLE')}],
        'output': [{'name': n, 'type': {'multiArrayType': {'dataType': 'DOUBLE', 'shapeRange': {'sizeRanges': [{'upperBound': -1}, {'lowerBound': k, 'upperBound': k}]}}}}
                   for n, k in (('oc', 2), ('ob', 4))]},
        'nonMaximumSuppression': {'pickTop': {'perClass': per}, 'stringClassLabels': {'vector': ['a', 'b']}, 'iouThreshold': .45, 'confidenceThreshold': .2, 'confidenceInputFeatureName': 'c',
                                  'coordinatesInputFeatureName': 'b', 'confidenceOutputFeatureName': 'oc', 'coordinatesOutputFeatureName': 'ob'}},
          [('c', 'f64', (4, 2), [.9, .1, .3, .8, .7, .2, .1, .15]), ('b', 'f64', (4, 4), [1, 1, 2, 2, 1.2, 1, 2, 2, 5, 5, 2, 2, 8, 8, 1, 1])])
for scheme in ('uniformWeighting', 'inverseDistanceWeighting'):
    write('knn_' + scheme[:3], {**classifier('s', version=4), 'isUpdatable': True, 'kNearestNeighborsClassifier': {
        'nearestNeighborsIndex': {'numberOfDimensions': 3, 'floatSamples': [{'vector': noise(i, 3)} for i in range(6)], 'linearIndex': {}, 'squaredEuclideanDistance': {}},
        'numberOfNeighbors': {'defaultValue': 3, 'range': {'minValue': 1, 'maxValue': 10}}, 'stringClassLabels': {'vector': ['a', 'b', 'a', 'c', 'b', 'c']}, 'defaultStringLabel': 'none', scheme: {}}},
          [('x', 'f32', (3,), [.1, .2, -.3])])

# A pipeline: a scaler, then a linear classifier
write('pipeline', {**classifier('s'), 'pipelineClassifier': {'pipeline': {'names': ['one', 'two'], 'models': [
    {'specificationVersion': 1, 'description': {'input': [feature], 'output': [{'name': 'scaled', 'type': d3}]}, 'scaler': {'shiftValue': [1, 2, 3], 'scaleValue': [2, 3, .5]}},
    {**classifier('s', inputs=({'name': 'scaled', 'type': d3},)), 'glmClassifier': {'weights': [{'value': noise(4, 3)}], 'offset': [.3], **few('s', 2)}}]}}}, x3)

# A model with inputs of every type, to describe (coreml-test.m has the class; it isn't run)
if only in 'nn_types':
    def f(name, **kind):
        return {'name': name, 'type': kind}

    def picture(color, **sizes):
        return {'width': 4, 'height': 3, 'colorSpace': color, **sizes}

    save(folder, 'nn_types', {'specificationVersion': 8, 'customModel': {'className': 'FinchTestModel', 'parameters': {'p': {'intValue': 4}}}, 'description': {
        'metadata': {'shortDescription': 'every type', 'versionString': '2', 'license': 'none'}, 'output': [f('d', doubleType={})], 'input': [
            f('i', int64Type={}), f('d', doubleType={}), f('s', stringType={}), f('img', imageType=picture('RGB')), f('imgg', imageType=picture('GRAYSCALE')),
            f('imge', imageType=picture('RGB', enumeratedSizes={'sizes': [{'width': 4, 'height': 3}, {'width': 8, 'height': 6}]})),
            f('imgr', imageType=picture('RGB', imageSizeRange={'widthRange': {'lowerBound': 2, 'upperBound': 9}, 'heightRange': {'lowerBound': 1, 'upperBound': -1}})),
            f('a', **array([3], 'DOUBLE')), f('ae', multiArrayType={'shape': [2, 3], 'dataType': 'FLOAT32', 'enumeratedShapes': {'shapes': [{'shape': [2, 3]}, {'shape': [4, 3]}]}}),
            f('ar', multiArrayType={'shape': [2, 3], 'dataType': 'INT32', 'shapeRange': {'sizeRanges': [{'lowerBound': 1, 'upperBound': -1}, {'lowerBound': 3, 'upperBound': 5}]}}),
            f('di', dictionaryType={'int64KeyType': {}}), f('ds', dictionaryType={'stringKeyType': {}}),
            f('qi', sequenceType={'int64Type': {}, 'sizeRange': {'lowerBound': 1, 'upperBound': 3}}),
            f('qs', sequenceType={'stringType': {}, 'sizeRange': {'lowerBound': 0, 'upperBound': -1}})]}})
