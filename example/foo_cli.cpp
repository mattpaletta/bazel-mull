#include <cstdlib>
#include <iostream>
#include <vector>

#include "example/foo_lib.h"

// Prints the sum of its arguments.
int main(int argc, char** argv) {
  std::vector<int> values;
  for (int i = 1; i < argc; ++i) {
    values.push_back(std::atoi(argv[i]));
  }
  std::cout << foo::sum(values) << "\n";
}
