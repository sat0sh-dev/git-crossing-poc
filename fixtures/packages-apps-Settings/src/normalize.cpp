#include "settings/normalize.h"

#include <algorithm>
#include <cctype>

namespace settings {

std::string normalize_key(const std::string& value) {
  std::string result = value;
  std::transform(result.begin(), result.end(), result.begin(), [](const unsigned char character) {
    return static_cast<char>(std::tolower(character));
  });
  return result;
}

}  // namespace settings
