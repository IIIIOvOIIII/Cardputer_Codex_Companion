#include "probe/keyboard_probe.hpp"

#ifdef ESP_PLATFORM
#include "esp_err.h"
#include "esp_log.h"
#include "esp_hidd.h"
#include "esp_timer.h"
#endif

namespace {
constexpr uint8_t kKeyboardReportMapIndex = 0;
constexpr uint8_t kKeyboardReportId = 1;
constexpr uint8_t kKeyboardReportSendAttempts = 5;
constexpr char kTag[] = "keyboard-probe";
}  // namespace

#ifdef ESP_PLATFORM
EspHidReportSink::EspHidReportSink(esp_hidd_dev_t* hid_device)
    : hid_device_(hid_device) {}

bool EspHidReportSink::send_report(const HidReport& report) {
  if (!hid_device_) {
    return false;
  }

  esp_err_t status = ESP_FAIL;
  for (uint8_t attempt = 0; attempt < kKeyboardReportSendAttempts; ++attempt) {
    status = esp_hidd_dev_input_set(
        hid_device_,
        kKeyboardReportMapIndex,
        kKeyboardReportId,
        const_cast<uint8_t*>(reinterpret_cast<const uint8_t*>(&report)),
        sizeof(report));
    if (status == ESP_OK) {
      break;
    }
    vTaskDelay(1);
  }
  if (status != ESP_OK) {
    ESP_LOGW(kTag, "failed to send keyboard report after %u attempts: %s (%d)",
             static_cast<unsigned>(kKeyboardReportSendAttempts),
             esp_err_to_name(status), static_cast<int>(status));
  }
  return status == ESP_OK;
}
#endif

KeyboardProbe::KeyboardProbe(KeyboardReportSink& report_sink)
    : engine_(), active_usages_{}, report_sink_(&report_sink) {
#ifdef ESP_PLATFORM
  initialize_report_sink_mutex();
  begin_sender_queue_and_task();
#endif
}

#ifdef ESP_PLATFORM
KeyboardProbe::KeyboardProbe(esp_hidd_dev_t* hid_device)
    : engine_(),
      active_usages_(),
      esp_report_sink_(hid_device),
      report_sink_(&esp_report_sink_) {
  initialize_report_sink_mutex();
  begin_sender_queue_and_task();
}
#endif

bool KeyboardProbe::send_report(const HidReport& report) {
  if (report_sink_ == nullptr) {
    return false;
  }
#ifdef ESP_PLATFORM
  if (report_sink_mutex_ == nullptr) {
    initialize_report_sink_mutex();
  }
  if (report_sink_mutex_ == nullptr ||
      xSemaphoreTake(report_sink_mutex_, pdMS_TO_TICKS(1000)) != pdTRUE) {
    return false;
  }
  const bool sent = report_sink_->send_report(report);
  xSemaphoreGive(report_sink_mutex_);
  return sent;
#else
  return report_sink_->send_report(report);
#endif
}

void KeyboardProbe::emit_stable_key_event(const StableKeyEvent& event) {
  if (event.pressed) {
    bool present = false;
    for (size_t index = 0; index < active_usage_count_; ++index) {
      if (active_usages_[index] == event.physical_key) {
        present = true;
        break;
      }
    }
    if (!present) {
      if (active_usage_count_ >= active_usages_.size()) {
        release_state();
        return;
      }
      active_usages_[active_usage_count_++] = event.physical_key;
    }
  } else {
    size_t write_index = 0;
    for (size_t index = 0; index < active_usage_count_; ++index) {
      if (active_usages_[index] != event.physical_key) {
        active_usages_[write_index++] = active_usages_[index];
      }
    }
    active_usage_count_ = static_cast<uint8_t>(write_index);
  }

  send_report_for_usages(std::span<const uint8_t>(active_usages_.data(),
                                                  active_usage_count_));
}

void KeyboardProbe::send_report_for_usages(std::span<const uint8_t> usages) {
  const HidResult result = engine_.make_report(0, usages);
  if (result.error != HidError::none) {
    release_state();
    return;
  }

  send_report(result.report);
  send_report(engine_.release_all());
}

void KeyboardProbe::enqueue_stable_key_event(const StableKeyEvent& event) {
#ifdef ESP_PLATFORM
  const int64_t queued_at_us = static_cast<int64_t>(esp_timer_get_time());
  const HidSenderEvent sender_event{
      .kind = HidSenderEventKind::stable_key,
      .stable_key = event,
  };
  const bool queued_ok = enqueue_hid_sender_event(sender_event);
  portENTER_CRITICAL(&hid_metrics_lock_);
  hid_latency_metrics_.observe(event.stable_at_us, queued_at_us, queued_ok);
  if (!queued_ok) {
    ++hid_queue_overflow_count_;
  }
  portEXIT_CRITICAL(&hid_metrics_lock_);
#else
  emit_stable_key_event(event);
  hid_latency_metrics_.observe(event.stable_at_us, event.stable_at_us, true);
#endif
}

bool KeyboardProbe::send_complete_report(const HidReport& report,
                                         int64_t stable_at_us) {
#ifdef ESP_PLATFORM
  const HidSenderEvent event{
      .kind = HidSenderEventKind::complete_report,
      .report = report,
  };
  const bool queued = enqueue_hid_sender_event(event);
  const int64_t now = esp_timer_get_time();
  observe_product_hid_event(stable_at_us ? stable_at_us : now, now, queued);
  return queued;
#else
  (void)stable_at_us;
  return send_report(report);
#endif
}

bool KeyboardProbe::transmit_chord(const HidSenderEvent& event) {
  const bool pressed = send_report(event.report);
#ifdef ESP_PLATFORM
  if (pressed) vTaskDelay(pdMS_TO_TICKS(event.hold_ms));
#endif
  const bool released = send_report(HidReport{});
  return pressed && released;
}

bool KeyboardProbe::send_chord(const HidReport& report, uint16_t hold_ms) {
  // A single queue slot reserves both edges. Only the serialized macro and
  // G0 tasks wait for the BLE result, never the scanner or the UI task.
  HidSenderEvent event{
      .kind = HidSenderEventKind::chord,
      .hold_ms = hold_ms,
      .report = report,
  };
#ifdef ESP_PLATFORM
  event.waiter = xTaskGetCurrentTaskHandle();
  next_chord_ticket_ += 2;
  event.ticket = next_chord_ticket_;
  event.expires = xTaskGetTickCount() + pdMS_TO_TICKS(400);
  const int64_t started = esp_timer_get_time();
  const bool queued = enqueue_hid_sender_event(event);
  observe_product_hid_event(started, esp_timer_get_time(), queued);
  if (!queued) return false;

  // Never mistake a late completion from a previous timeout for this tap.
  TickType_t remaining = pdMS_TO_TICKS(500);
  TimeOut_t timeout;
  vTaskSetTimeOutState(&timeout);
  uint32_t ack = 0;
  while (xTaskNotifyWait(0, UINT32_MAX, &ack, remaining) == pdTRUE) {
    if ((ack & ~1u) == event.ticket) return (ack & 1u) != 0;
    if (xTaskCheckForTimeOut(&timeout, &remaining) != pdFALSE) break;
  }
  return false;
#else
  return transmit_chord(event);
#endif
}

void KeyboardProbe::release_all() {
  release_state();
}

void KeyboardProbe::synthetic_10k_source_events(
    std::span<const StableKeyEvent> events) {
  for (const StableKeyEvent& event : events) {
    enqueue_stable_key_event(event);
  }
}

void KeyboardProbe::release_state() {
  active_usage_count_ = 0;
  send_report(engine_.release_all());
}

void KeyboardProbe::abort_macro() {
  release_state();
}

void KeyboardProbe::on_mode_changed() {
  release_state();
}

void KeyboardProbe::on_ble_disconnected() {
  release_state();
}

void KeyboardProbe::on_scanner_fault() {
  release_state();
}

void KeyboardProbe::on_controlled_reboot() {
  release_state();
}

void KeyboardProbe::observe_product_hid_event(
    int64_t stable_at_us, int64_t queued_at_us, bool queued_ok) {
#ifdef ESP_PLATFORM
  portENTER_CRITICAL(&hid_metrics_lock_);
#endif
  hid_latency_metrics_.observe(stable_at_us, queued_at_us, queued_ok);
  if (!queued_ok) {
#ifdef ESP_PLATFORM
    ++hid_queue_overflow_count_;
#endif
  }
#ifdef ESP_PLATFORM
  portEXIT_CRITICAL(&hid_metrics_lock_);
#endif
}

void KeyboardProbe::set_web_pairing_physical_sink(
    WebPairingPhysicalSink* sink) {
  web_pairing_sink_ = sink;
}

void KeyboardProbe::on_physical_web_pairing_window(
    std::string_view eight_digit_code, uint64_t now_ms) {
  if (web_pairing_sink_ != nullptr) {
    web_pairing_sink_->open_pairing_window(eight_digit_code, now_ms);
  }
}

void KeyboardProbe::on_physical_web_pairing_confirmation(bool accepted,
                                                        uint64_t now_ms) {
  if (web_pairing_sink_ != nullptr) {
    web_pairing_sink_->confirm_pairing(accepted, now_ms);
  }
}

HidLatencyMetrics KeyboardProbe::hid_latency_metrics() const {
#ifdef ESP_PLATFORM
  portENTER_CRITICAL(&hid_metrics_lock_);
  const HidLatencyMetrics snapshot = hid_latency_metrics_;
  portEXIT_CRITICAL(&hid_metrics_lock_);
  return snapshot;
#else
  return hid_latency_metrics_;
#endif
}

uint32_t KeyboardProbe::hid_p95_upper_bound_us() const {
#ifdef ESP_PLATFORM
  portENTER_CRITICAL(&hid_metrics_lock_);
#endif
  const uint32_t snapshot =
      hid_latency_metrics_.p95_upper_bound_us();
#ifdef ESP_PLATFORM
  portEXIT_CRITICAL(&hid_metrics_lock_);
#endif
  return snapshot;
}

HidRuntimeSummary KeyboardProbe::hid_runtime_summary() const {
#ifdef ESP_PLATFORM
  portENTER_CRITICAL(&hid_metrics_lock_);
#endif
  const HidRuntimeSummary snapshot{
      .generated = hid_latency_metrics_.generated,
      .queued = hid_latency_metrics_.queued,
      .queue_failures = hid_latency_metrics_.queue_failures,
      .p95_upper_bound_us =
          hid_latency_metrics_.p95_upper_bound_us(),
  };
#ifdef ESP_PLATFORM
  portEXIT_CRITICAL(&hid_metrics_lock_);
#endif
  return snapshot;
}

uint32_t KeyboardProbe::hid_queue_overflow_count() const {
#ifdef ESP_PLATFORM
  portENTER_CRITICAL(&hid_metrics_lock_);
  const uint32_t snapshot = hid_queue_overflow_count_;
  portEXIT_CRITICAL(&hid_metrics_lock_);
  return snapshot;
#else
  return 0;
#endif
}

#ifdef ESP_PLATFORM
TaskHandle_t KeyboardProbe::hid_sender_task() const {
  return hid_sender_task_;
}

void KeyboardProbe::initialize_report_sink_mutex() {
  if (report_sink_mutex_ != nullptr) {
    return;
  }
  report_sink_mutex_ = xSemaphoreCreateMutexStatic(
      &report_sink_mutex_storage_);
}

void KeyboardProbe::begin_sender_queue_and_task() {
  hid_queue_ = xQueueCreateStatic(
      kHidQueueDepth, sizeof(HidSenderEvent), hid_queue_buffer_.data(),
      &hid_queue_storage_);
  if (hid_queue_ == nullptr) {
    return;
  }

  hid_sender_task_ = xTaskCreateStatic(
      hid_sender_entry, "keyboard-hid", kHidSenderTaskStackBytes, this,
      tskIDLE_PRIORITY + 1, hid_sender_stack_.data(),
      &hid_sender_task_storage_);
}

bool KeyboardProbe::enqueue_hid_sender_event(
    const HidSenderEvent& event) {
  return hid_queue_ != nullptr && hid_sender_task_ != nullptr &&
         xQueueSend(hid_queue_, &event, 0) == pdTRUE;
}

void KeyboardProbe::hid_sender_entry(void* argument) {
  static_cast<KeyboardProbe*>(argument)->hid_sender_loop();
}

void KeyboardProbe::hid_sender_loop() {
  HidSenderEvent event{};
  while (true) {
    if (xQueueReceive(hid_queue_, &event, portMAX_DELAY) == pdTRUE) {
      if (event.kind == HidSenderEventKind::complete_report) {
        send_report(event.report);
      } else if (event.kind == HidSenderEventKind::chord) {
        const bool fresh =
            static_cast<int32_t>(event.expires - xTaskGetTickCount()) > 0;
        const bool sent = fresh && transmit_chord(event);
        xTaskNotify(event.waiter, event.ticket | (sent ? 1u : 0u),
                    eSetValueWithOverwrite);
      } else {
        emit_stable_key_event(event.stable_key);
      }
    }
  }
}
#endif
