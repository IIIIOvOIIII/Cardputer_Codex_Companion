#include "product/pin_rotation.hpp"

#include <algorithm>

bool pin_value_is_valid(std::string_view pin) {
  return pin.size() == 8 &&
         std::all_of(pin.begin(), pin.end(),
                     [](char value) { return value >= '0' && value <= '9'; });
}

bool constant_time_pin_equal(std::string_view lhs, std::string_view rhs) {
  uint8_t different = static_cast<uint8_t>(lhs.size() ^ rhs.size());
  for (std::size_t index = 0; index < 8; ++index) {
    const uint8_t left =
        index < lhs.size() ? static_cast<uint8_t>(lhs[index]) : 0;
    const uint8_t right =
        index < rhs.size() ? static_cast<uint8_t>(rhs[index]) : 0;
    different |= left ^ right;
  }
  return different == 0;
}

PinRotationState::PinRotationState(std::string_view current_pin) {
  if (pin_value_is_valid(current_pin)) current_ = current_pin;
}

void PinRotationState::set_current(
    std::string_view pin,
    uint32_t revision
) {
  if (!pin_value_is_valid(pin)) return;
  current_ = pin;
  revision_ = revision;
}

PinAuthorization PinRotationState::authorize(std::string_view candidate) const {
  return pin_value_is_valid(candidate) && constant_time_pin_equal(candidate, current_)
      ? PinAuthorization::current : PinAuthorization::denied;
}
