#include "integration/status.h"

#include "platform_base/math.h"
#include "settings/normalize.h"
#include "vendor_demo/product.h"

namespace integration {

std::string status_line() {
  return settings::normalize_key(vendor_demo::product_name()) + ":" +
         std::to_string(platform_base::add(20, 22));
}

}  // namespace integration
