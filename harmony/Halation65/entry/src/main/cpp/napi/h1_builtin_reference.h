#pragma once

#include "lut_types.h"

namespace h1_builtin {
void FillReferenceBase(lut_engine::color::ParsedCubeLut& out);
void FillReferenceLook(lut_engine::color::ParsedCubeLut& out);
}  // namespace h1_builtin