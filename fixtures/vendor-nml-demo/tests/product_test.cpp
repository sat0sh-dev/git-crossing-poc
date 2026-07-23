#include "vendor_demo/product.h"

#include <iostream>

int main() {
  if (vendor_demo::product_name() != "NML Demo") {
    std::cerr << "vendor_demo::product_name test failed\n";
    return 1;
  }
  std::cout << "vendor-nml-demo: PASS\n";
  return 0;
}
