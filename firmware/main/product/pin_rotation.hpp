#pragma once

#include <cstdint>
#include <string>
#include <string_view>


enum class PinAuthorization : uint8_t {
  denied,
  current,
};

class PinRotationState {
 public:
  explicit PinRotationState(std::string_view current_pin = {});

  void set_current(std::string_view pin, uint32_t revision);
  PinAuthorization authorize(std::string_view candidate) const;
  [[nodiscard]] uint32_t revision() const { return revision_; }

 private:
  std::string current_;
  uint32_t revision_ = 0;
};

bool pin_value_is_valid(std::string_view pin);
bool constant_time_pin_equal(std::string_view lhs, std::string_view rhs);

