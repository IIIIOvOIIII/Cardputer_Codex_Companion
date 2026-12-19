#include <cassert>

#include "product/pin_rotation.hpp"

int main() {
  PinRotationState state;
  assert(state.authorize("") == PinAuthorization::denied);
  state.set_current("12345678", 7);
  assert(state.authorize("12345678") == PinAuthorization::current);
  assert(state.authorize("wrong") == PinAuthorization::denied);
  state.set_current("1234abcd", 8);
  assert(state.revision() == 7);
  assert(state.authorize("12345678") == PinAuthorization::current);
  state.set_current("87654321", 8);
  assert(state.revision() == 8);
  assert(state.authorize("12345678") == PinAuthorization::denied);
  assert(state.authorize("87654321") == PinAuthorization::current);
  assert(state.authorize("12345678") == PinAuthorization::denied);
  return 0;
}
