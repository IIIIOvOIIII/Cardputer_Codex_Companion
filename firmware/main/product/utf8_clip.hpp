#pragma once
#include <string>
#include <string_view>

inline std::string utf8_clip(std::string_view value, size_t limit) {
  if (value.size() <= limit) return std::string(value);
  while (limit && (static_cast<unsigned char>(value[limit]) & 0xc0) == 0x80) --limit;
  return std::string(value.substr(0, limit));
}
