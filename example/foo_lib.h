#pragma once

#include <vector>

namespace foo {

// Whether value is in [low, high].
bool in_range(int value, int low, int high);

// Sum of the values, 0 if there are none.
int sum(const std::vector<int>& values);

}  // namespace foo
