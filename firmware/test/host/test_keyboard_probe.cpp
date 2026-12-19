#include <array>
#include <cassert>
#include <string>
#include <vector>

#include "probe/keyboard_probe.hpp"

struct RecordingSink final : KeyboardReportSink {
  bool send_report(const HidReport& report) override {
    reports.push_back(report);
    return reports.size() != fail_at;
  }

  size_t fail_at = 0;
  std::vector<HidReport> reports;
};

struct RecordingPhysicalPairingSink final : WebPairingPhysicalSink {
  void open_pairing_window(std::string_view eight_digit_code,
                           uint64_t now_ms) override {
    code.assign(eight_digit_code);
    opened_at_ms = now_ms;
  }

  void confirm_pairing(bool accepted, uint64_t now_ms) override {
    confirmation = accepted;
    confirmed_at_ms = now_ms;
  }

  std::string code;
  uint64_t opened_at_ms = 0;
  uint64_t confirmed_at_ms = 0;
  bool confirmation = false;
};

int main() {
  RecordingSink sink;
  KeyboardProbe probe(sink);
  RecordingPhysicalPairingSink pairing;
  probe.set_web_pairing_physical_sink(&pairing);
  probe.on_physical_web_pairing_window("12345678", 1000);
  probe.on_physical_web_pairing_confirmation(true, 2000);
  assert(pairing.code == "12345678");
  assert(pairing.opened_at_ms == 1000);
  assert(pairing.confirmation);
  assert(pairing.confirmed_at_ms == 2000);

  const HidReport chord{
      .modifiers = 0x01,
      .reserved = 0,
      .keys = {0x06, 0x19, 0, 0, 0, 0},
  };
  for (size_t failed : {0, 1, 2}) {
    RecordingSink transport;
    transport.fail_at = failed;
    KeyboardProbe device(transport);
    assert(device.send_chord(chord, 30) == (failed == 0));
    assert(transport.reports.size() == 2);
    assert(transport.reports.front() == chord);
    assert(transport.reports.back() == HidReport{});
  }
  assert(probe.send_complete_report(chord));
  assert(sink.reports.size() == 1);
  assert(sink.reports.back() == chord);
  probe.release_all();
  assert(sink.reports.size() == 2);
  assert(sink.reports.back() == HidReport{});
  sink.reports.clear();

  probe.enqueue_stable_key_event(StableKeyEvent{.physical_key = 0x06, .pressed = true});
  assert(sink.reports.size() == 2);
  assert(sink.reports[0].modifiers == 0);
  assert(sink.reports[0].keys[0] == 0x06);
  assert(sink.reports[1] == HidReport{});

  sink.reports.clear();
  for (uint8_t key = 0x06; key <= 0x0B; ++key) {
    probe.enqueue_stable_key_event(StableKeyEvent{.physical_key = key, .pressed = true});
  }
  assert(sink.reports.back() == HidReport{});
  const size_t after_six = sink.reports.size();

  probe.enqueue_stable_key_event(StableKeyEvent{.physical_key = 0x0C, .pressed = true});
  assert(sink.reports.size() == after_six + 1);
  assert(sink.reports.back() == HidReport{});

  const size_t before_abort = sink.reports.size();
  probe.enqueue_stable_key_event(StableKeyEvent{.physical_key = 0x6D, .pressed = true});
  assert(sink.reports.size() == before_abort + 2);
  probe.abort_macro();
  assert(sink.reports.back() == HidReport{});
  probe.on_mode_changed();
  assert(sink.reports.back() == HidReport{});
  probe.on_ble_disconnected();
  assert(sink.reports.back() == HidReport{});
  probe.on_scanner_fault();
  assert(sink.reports.back() == HidReport{});
  probe.on_controlled_reboot();
  assert(sink.reports.back() == HidReport{});

  sink.reports.clear();
  std::vector<StableKeyEvent> synthetic_events;
  synthetic_events.reserve(10000);
  for (uint16_t i = 0; i < 10000; ++i) {
    synthetic_events.push_back(StableKeyEvent{
        .physical_key = static_cast<uint8_t>(0x40 + (i % 6)),
        .pressed = true});
  }
  probe.synthetic_10k_source_events(synthetic_events);
  assert(sink.reports.size() == 10000 * 2);
  assert(sink.reports.back() == HidReport{});

  RecordingSink product_sink;
  KeyboardProbe product_probe(product_sink);
  product_probe.observe_product_hid_event(1'000, 20'901, true);
  const HidLatencyMetrics product_metrics =
      product_probe.hid_latency_metrics();
  assert(product_metrics.generated == 1);
  assert(product_metrics.queued == 1);
  assert(product_metrics.p95_upper_bound_us() == 20'000);
  const HidRuntimeSummary product_summary =
      product_probe.hid_runtime_summary();
  assert(product_summary.generated == 1);
  assert(product_summary.queued == 1);
  assert(product_summary.queue_failures == 0);
  assert(product_summary.p95_upper_bound_us == 20'000);

  return 0;
}
