// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "model.h"

namespace cm {
std::unique_ptr<Runner> simpleRunner(const spec::Model &model);      // none when its kind isn't supported
void classified(const spec::ModelDescription &d, const Labels &labels, const std::vector<double> &probabilities, Features &out);
Feature labelAt(const Labels &labels, int64_t i);
}
