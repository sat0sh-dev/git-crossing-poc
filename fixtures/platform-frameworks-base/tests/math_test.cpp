#include "platform_base/math.h"

#include <iostream>

int main() {
  if (platform_base::add(20, 22) != 42) {
    std::cerr << "platform_base::add test failed\n";
    return 1;
  }
  std::cout << "platform-frameworks-base: PASS\n";
  return 0;
}
