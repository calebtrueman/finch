# Core ML

`CoreML.framework` loads trained models and computes predictions from them. Chrome, every
Electron app and about a dozen others link it. Finch's is written for Finch
(`userland/CoreML`), and computes everything on the CPU, over Finch's
[Accelerate](ACCELERATE.md). There is no GPU or Neural Engine path, and
`MLAllComputeDevices()` says so: it lists one `MLCPUComputeDevice`.

## Parts

```
engine/          C++, namespace cm; nothing of Foundation
  wire.h         a bounds-checked protobuf reader
  mil*.cpp       ML Programs, from a .mlmodel (mil-spec) or Apple's model.mil (mil-text)
  blobs.cpp      weight files
  exec.cpp       checks a program when it is loaded, then runs its operations
  ops-*.cpp      the operations; kernels.cpp has the arithmetic, over vDSP, vForce, BLAS and BNNS
  layers.cpp     turns a neural network's layers into operations
  simple.cpp     linear models, trees, SVMs, nearest neighbors, scalers, encoders
  model.cpp      one Runner for each kind of model, and pipelines
gen-spec.py      makes spec.h and spec.cpp from coremltools' .proto files
*.m, *.mm        the Objective-C API
*.swift          the Swift half, which lives in the framework itself, as in macOS 26
build.sh
```

The message structures come from coremltools 9.0's `mlmodel/format/*.proto` (BSD-3-Clause)
when Finch is built; the protobuf library isn't used. `libswiftCoreML` re-exports the
framework, as Apple's.

## Files

`+[MLModel compileModelAtURL:]` takes a `.mlmodel` or a `.mlpackage`. The model is read and
its runner built, so a model that can't run fails here with an `MLModelError`, not later.
The result is a `.mlmodelc` folder with `coremldata.bin` (Apple's header, then the
whole model) and the package's weights. Apple's framework isn't meant to read it.

Of the `.mlmodelc` folders that Apple's compiler makes, and apps ship:

- ML Programs (`model.mil`, `weights/weight.bin`, `coremldata.bin`) load and run.
- The kinds whose `coremldata.bin` has the whole model load and run.
- Neural networks in Apple's `espresso` files, tree ensembles (`_B0000.DAT`), nearest
  neighbor classifiers and compiled pipelines don't load. The error says so.

Models are untrusted. Every length, offset, shape, axis and index is checked when it is
read, sizes are multiplied with overflow checks, and constants are only taken from inside
their file. An operation, layer, parameter or model kind that Finch doesn't know makes
loading fail; nothing is skipped or approximated.

## What runs

**ML Programs** (iOS 15 to iOS 18 operation sets): elementwise arithmetic, comparisons and
logic, activations, convolutions (1, 2 and 3 dimensions, groups, dilations, transposed),
pooling, normalizations, `matmul`, `linear`, `einsum`, scaled dot product attention,
reductions, `topk`, `argsort`, gather and scatter in every form, slicing, reshaping,
padding, resizing and cropping, LSTM, GRU and RNN, non-maximum suppression, quantized and
compressed constants (`constexpr_*`), lists, `cond` and `while_loop`, state, and `classify`.

**Neural networks**: nearly every layer. Not: custom layers, dynamic quantization, coupled
LSTM gates, batch normalization by the batch's own mean, and mean image preprocessing.

**Others**: linear regressors and classifiers, tree ensembles, support vector machines,
nearest neighbors, scaler, normalizer, imputer, one-hot encoder, dictionary and feature
vectorizers, categorical mapping, array feature extractor, non-maximum suppression, identity,
pipelines, and custom models (an app's class). Not: Bayesian probit regression, item
similarity, class confidence thresholding, and the kinds that need Apple's own text, sound
or vision models.

## What is missing

These symbols don't exist, so `tools/api-coverage.py` lists them:

- training: `MLUpdateTask`, `MLTask`, `MLUpdateContext`, `MLUpdateProgressHandlers`, `MLWritable`
- `MLCustomLayer`
- `MLModelCollection`, which downloads models from Apple's service
- `MLTensor` and what belongs to it in Swift

`-[MLComputePlan estimatedCostOfMLProgramOperation:]` always answers nil, as Finch has no
measurements to answer from. Encrypted models aren't supported.

## Differences from Apple's

Results:

- Finch adds up Float16 products in Float32; Apple's kernels do in Float16. The largest
  difference seen is 1.5e-3 of an output's largest value.
- A GRU with `reset_after` that gives a whole Float32 sequence follows the documented
  formula. Apple's result for it is another one, though its Float16 result and its result for
  the last step only follow the formula too.
- A GRU without `reset_after` whose activations are the usual ones resets after the
  product anyway in Float16, or if only its last step is asked for. Apple's CPU does, so
  Finch does.
- `forgetBias` of an LSTM layer and the epsilon of a `LOGSUM` reduction change nothing, as on Apple's.
- The old reshape layer in a network with the new shape mapping keeps five axes, where Apple's gives four.
- Nearest neighbor classifiers don't have Apple's `_debugNearest...` outputs.

Images: scaling to a size gives Apple's pixels within 1 level when it reduces by up to
2.5 times. Reductions by more than 4 use another filter on Apple's. Horizontal center crops are
one pixel off, crops that don't begin and end on whole pixels differ slightly, and scaled
gray images by a few levels.

Structures and archives:

- `MLModelStructure` lists a neural network's layers as the model has them, with Apple's
  names for their types. Apple's lists what its compiler made of them, sometimes several for one.
- Archived descriptions and configurations have other keys than Apple's in places. Each
  framework reads its own.
- `MLMultiArray` refuses unknown data types when it is made; Apple's fails when it is used.
- In Swift, indices beyond a slice that was written to stop the program; Apple's ignores the write.

## Checks

All against Apple's framework with `MLComputeUnitsCPUOnly`, by `tools/host-tests.sh`:

- `coreml-test`: 214 lines on arrays, feature values, providers, sequences, descriptions,
  constraints, images, states and errors; all the same.
- `coreml-models-test`: 1034 little models that `userland/tests/coreml/ops.py` and `kinds.py`
  write (nothing is downloaded), compiled by each framework itself, run once and compared by
  `tools/coreml_comparison.py`. Numbers may differ by 2e-5 (of the value, or of 1 if that is
  more), in Float16 by 2e-3 of the output's largest. The models known to differ are
  listed in the script with their reasons, and one that stops differing fails the test.
- `coreml-overlay-test`: 85 lines on the Swift half; all the same.

`userland/tests/coreml/fuzz.sh` builds the engine with ASan and UBSan and a program that
damages those models (protobuf fields, MIL text, weights, plain bytes), reads what is left,
and runs it if it loads. About 3.5 million damaged models found four integer overflows, a padding
list read beyond its end, and image sizes that asked for gigabytes; all fixed. The whole
framework was only given 8000 damaged models and 400 damaged `coremldata.bin` files,
without sanitizers. That found a crash on a model without a description, also fixed.

No large or trained model has been run, and speed hasn't been compared.
