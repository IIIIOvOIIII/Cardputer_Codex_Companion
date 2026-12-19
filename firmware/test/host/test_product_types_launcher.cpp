#include <cassert>

#include "product/product_types.hpp"

int main() {
  static_assert(kProductVersion == "1.5.0l");
  assert(kProductVersion == "1.5.0l");
  return 0;
}
