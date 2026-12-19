#include <cassert>

#include "product/product_types.hpp"

int main() {
  static_assert(kProductVersion == "1.3.7l");
  assert(kProductVersion == "1.3.7l");
  return 0;
}
