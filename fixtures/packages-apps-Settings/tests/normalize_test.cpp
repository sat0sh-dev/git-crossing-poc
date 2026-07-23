#include "settings/normalize.h"

#include <iostream>

int main() {
  if (settings::normalize_key("Demo.Menu") != "demo.menu") {
    std::cerr << "settings::normalize_key test failed\n";
    return 1;
  }
  std::cout << "packages-apps-Settings: PASS\n";
  return 0;
}
