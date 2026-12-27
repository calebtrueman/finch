// SPDX-License-Identifier: MIT OR Apache-2.0
// Neural networks: their layers, as the operations that ML Programs are made of.
#pragma once
#include "mil.h"

namespace spec { struct NeuralNetworkLayer; struct NeuralNetworkPreprocessing; }

namespace cm {
struct Network {
    std::shared_ptr<const mil::Program> program;    // one function, "main", over fp32 values
    std::vector<std::string> layers;                 // the type of each layer, for its description
};
struct NetworkInput { std::string name; bool image; int64_t channels; bool blueFirst; };
Network translate(const std::vector<spec::NeuralNetworkLayer> &layers, const std::vector<spec::NeuralNetworkPreprocessing> &preprocessing,
                  const std::vector<NetworkInput> &inputs, const std::vector<std::string> &outputs);
}
