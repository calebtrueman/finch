// SPDX-License-Identifier: MIT OR Apache-2.0
// What the files about pixel formats share.
#pragma once
#include "soft.h"
const float *soft_srgb_linear();                     // of 256 values
const SoftFormat *soft_compressed_format(unsigned format);
