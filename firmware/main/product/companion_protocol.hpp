#pragma once

#include <array>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

#include "product/profile.hpp"
#include "product/pet_bundle.hpp"

inline constexpr uint64_t kCompanionStaleAfterMs = 30000;

enum class CodexLimitScope : uint8_t { codex, spark };
enum class CodexLimitWindow : uint8_t { five_hours, weekly };

struct CodexLimitUsage {
  CodexLimitScope scope = CodexLimitScope::codex;
  CodexLimitWindow window = CodexLimitWindow::five_hours;
  uint8_t used_percent = 0;

  bool operator==(const CodexLimitUsage&) const = default;
};

struct CompanionSnapshot {
  uint64_t sequence = 0;
  std::string instance_id;
  uint64_t action_ack = 0;
  bool action_ok = false;
  std::string session_id;
  std::string title;
  std::string cwd;
  std::string state;
  uint8_t approvals = 0;
  uint8_t inputs = 0;
  std::string pet_id;
  std::string pet_digest;
  PetState pet_state = PetState::idle;
  std::string model;
  std::string thinking_level;
  std::optional<bool> fast;
  std::array<CodexLimitUsage, 4> limits{};
  uint8_t limit_count = 0;
};

enum class CompanionMessageResult : uint8_t {
  snapshot,
  ignored,
  invalid,
  resync_required,
};

struct PendingAction {
  CodexAction action = CodexAction::none;
  uint32_t id = 0;
  std::string instance;
  uint64_t target = 0;
  uint64_t expires = 0;
  bool refresh = false;
};

class CompanionProtocol {
 public:
  CompanionMessageResult apply(std::string_view json, uint64_t now_ms);
  void heartbeat(uint64_t now_ms);
  bool queue(CodexAction action, uint64_t now, uint32_t id);
  PendingAction poll(uint64_t now);
  const char* outcome() const { return outcome_; }
  bool needs_snapshot(uint64_t now) const {
    return resync_ || stale(now) || (now >= updated_at_ms_ && now - updated_at_ms_ >= 12000);
  }
  bool online(uint64_t now) const {
    return last_contact_ms_ && now >= last_contact_ms_ && now - last_contact_ms_ < kCompanionStaleAfterMs;
  }
  [[nodiscard]] const CompanionSnapshot& snapshot() const { return snapshot_; }
  [[nodiscard]] bool stale(uint64_t now_ms) const;

 private:
  PendingAction pending_{};
  const char* outcome_ = "";
  CompanionSnapshot snapshot_{};
  uint64_t updated_at_ms_ = 0;
  bool has_snapshot_ = false;
  bool resync_ = false;
  uint64_t last_contact_ms_ = 0;
};

CodexAction parse_codex_action(std::string_view value);
std::string_view codex_action_name(CodexAction action);
PetState effective_pet_state(bool companion_stale, PetState snapshot_state);
