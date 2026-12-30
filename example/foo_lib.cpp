#include "example/foo_lib.h"

namespace foo {

bool in_range(int value, int low, int high) {
  return value >= low && value <= high;
}

int sum(const std::vector<int>& values) {
  int result = 0;
  for (int value : values) {
    result += value;
  }
  return result;
}

}  // namespace foo
