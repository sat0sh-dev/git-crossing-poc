#include "integration/status.h"

#include <iostream>

int main() {
  if (integration::status_line() != "nml demo:42") {
    std::cerr << "integration status test failed: " << integration::status_line() << "\n";
    return 1;
  }
  std::cout << "integration: PASS\n";
  return 0;
}
