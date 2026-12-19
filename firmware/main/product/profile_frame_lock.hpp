#pragma once

#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

// A decoded pet frame and a temporary Profile compete for the same internal
// heap. Skip a frame while editing, but let the HTTP task wait for a frame.
class ProfileFrameLock {
 public:
  explicit ProfileFrameLock(TickType_t wait) {
    static StaticSemaphore_t storage{};
    static SemaphoreHandle_t mutex = xSemaphoreCreateMutexStatic(&storage);
    if (mutex != nullptr && xSemaphoreTake(mutex, wait) == pdTRUE) {
      held_ = mutex;
    }
  }
  ~ProfileFrameLock() {
    if (held_ != nullptr) xSemaphoreGive(held_);
  }
  ProfileFrameLock(const ProfileFrameLock&) = delete;
  ProfileFrameLock& operator=(const ProfileFrameLock&) = delete;
  bool locked() const { return held_ != nullptr; }

 private:
  SemaphoreHandle_t held_ = nullptr;
};
