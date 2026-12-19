#include "product/companion_protocol.hpp"
#include "product/utf8_clip.hpp"
#include "cJSON.h"
#include <algorithm>
#include <memory>
#include <cmath>

namespace {
const cJSON* field(const cJSON* obj, const char* name) {
  return cJSON_GetObjectItemCaseSensitive(obj, name);
}
std::string_view string_field(const cJSON* obj, const char* name) {
  const auto* item = field(obj, name);
  return cJSON_IsString(item) ? item->valuestring : "";
}
std::optional<uint64_t> integer_field(const cJSON* obj, const char* name) {
  const auto* item = field(obj, name);
  if (!cJSON_IsNumber(item)) return {};
  const double n = item->valuedouble;
  if (!(n >= 0 && n <= 9007199254740991.0) || n != std::floor(n)) return {};
  return static_cast<uint64_t>(n);
}
std::optional<bool> bool_field(const cJSON* obj, const char* name) {
  const auto* item = field(obj, name);
  if (!cJSON_IsBool(item)) return {};
  return cJSON_IsTrue(item);
}

bool valid_digest(std::string_view value) {
  if (value.size() != 64) return false;
  return std::all_of(value.begin(), value.end(), [](char character) {
    return (character >= '0' && character <= '9') ||
           (character >= 'a' && character <= 'f');
  });
}

PetState parse_pet_state(std::string_view value) {
  if (value == "working") return PetState::working;
  if (value == "waiting") return PetState::waiting;
  if (value == "review") return PetState::review;
  if (value == "failed") return PetState::failed;
  return PetState::idle;
}

std::optional<CodexLimitUsage> parse_limit(const cJSON* object) {
  const auto scope_value = string_field(object, "scope");
  const auto window_value = string_field(object, "window");
  const auto percent = integer_field(object, "used_percent");
  if (scope_value.empty() || window_value.empty() || !percent || *percent > 100) {
    return std::nullopt;
  }
  CodexLimitUsage usage;
  if (scope_value == "codex") {
    usage.scope = CodexLimitScope::codex;
  } else if (scope_value == "spark") {
    usage.scope = CodexLimitScope::spark;
  } else {
    return std::nullopt;
  }
  if (window_value == "5h") {
    usage.window = CodexLimitWindow::five_hours;
  } else if (window_value == "weekly") {
    usage.window = CodexLimitWindow::weekly;
  } else {
    return std::nullopt;
  }
  usage.used_percent = static_cast<uint8_t>(*percent);
  return usage;
}

// Keep parser recursion bounded on the HTTPS task's small stack.
bool bounded_json(std::string_view input) {
  unsigned depth = 0;
  bool quoted = false, escape = false;
  for (char c : input) {
    if (escape) { escape = false; continue; }
    if (quoted && c == '\\') { escape = true; continue; }
    if (c == '"') quoted = !quoted;
    if (quoted) continue;
    if ((c == '{' || c == '[') && ++depth > 6) return false;
    if ((c == '}' || c == ']') && !depth--) return false;
  }
  return depth == 0 && !quoted;
}
}  // namespace

CompanionMessageResult CompanionProtocol::apply(std::string_view body,
                                                uint64_t now_ms) {
  if (body.empty() || body.size() > 4096 || !bounded_json(body))
    return CompanionMessageResult::invalid;
  const char* end = nullptr;
  std::unique_ptr<cJSON, decltype(&cJSON_Delete)> doc(
      cJSON_ParseWithLengthOpts(body.data(), body.size(), &end, false), cJSON_Delete);
  const auto* json = doc.get();
  if (!cJSON_IsObject(json) || body.substr(end - body.data()).find_first_not_of(" \t\r\n")
      != std::string_view::npos) return CompanionMessageResult::invalid;
  if (string_field(json,"type") != "snapshot") return CompanionMessageResult::ignored;
  const auto sequence = integer_field(json, "sequence");
  const auto instance = string_field(json, "instance_id");
  if (!sequence || !*sequence || instance.size() > 40 ||
      (field(json, "instance_id") && instance.empty()))
    return CompanionMessageResult::invalid;
  // v2 always sends full snapshots. Gaps are safe, old frames are not.
  if (has_snapshot_ && !stale(now_ms) && instance == snapshot_.instance_id &&
      (instance.empty() ? (!resync_ && *sequence != snapshot_.sequence + 1)
                        : *sequence <= snapshot_.sequence)) {
    resync_ = true;
    return CompanionMessageResult::resync_required;
  }
  snapshot_.instance_id = instance;
  snapshot_.action_ack = integer_field(json, "action_ack").value_or(0);
  snapshot_.action_ok = bool_field(json, "action_ok").value_or(false);
  snapshot_.sequence = *sequence;
  snapshot_.session_id = utf8_clip(string_field(json, "session_id"), 64);
  snapshot_.title = utf8_clip(string_field(json, "title"), 64);
  snapshot_.cwd = utf8_clip(string_field(json, "cwd"), 96);
  snapshot_.state = utf8_clip(string_field(json, "state"), 24);
  snapshot_.approvals = static_cast<uint8_t>(
      std::min<uint64_t>(integer_field(json, "approvals").value_or(0), 255));
  snapshot_.inputs = static_cast<uint8_t>(
      std::min<uint64_t>(integer_field(json, "inputs").value_or(0), 255));
  snapshot_.pet_id = utf8_clip(string_field(json, "pet_id"), 64);
  const std::string digest = utf8_clip(string_field(json, "pet_digest"), 64);
  snapshot_.pet_digest = valid_digest(digest) ? digest : "";
  snapshot_.pet_state = parse_pet_state(
      string_field(json, "pet_state"));
  snapshot_.model = utf8_clip(string_field(json, "model"), 32);
  snapshot_.thinking_level =
      utf8_clip(string_field(json, "thinking_level"), 16);
  snapshot_.fast = bool_field(json, "fast");
  snapshot_.limits = {};
  snapshot_.limit_count = 0;
  const cJSON* limits = field(json, "limits");
  if (cJSON_IsArray(limits)) {
    unsigned inspected = 0;
    const cJSON* item;
    cJSON_ArrayForEach(item, limits) {
      if (++inspected > snapshot_.limits.size()) break;
      if (auto row = parse_limit(item)) snapshot_.limits[snapshot_.limit_count++] = *row;
    }
  }
  if (pending_.action != CodexAction::none) {
    const bool acknowledged = pending_.instance == instance &&
        pending_.id == snapshot_.action_ack;
    outcome_ = acknowledged ? (snapshot_.action_ok ? "DONE" : "REJECTED") : "STALE";
    pending_ = {};
  }
  resync_ = false;
  has_snapshot_ = true;
  updated_at_ms_ = now_ms;
  return CompanionMessageResult::snapshot;
}

PetState effective_pet_state(bool companion_stale,
                             PetState snapshot_state) {
  return companion_stale ? PetState::waiting : snapshot_state;
}

void CompanionProtocol::heartbeat(uint64_t now_ms) {
  last_contact_ms_ = now_ms;
}

bool CompanionProtocol::stale(uint64_t now_ms) const {
  return !has_snapshot_ || (now_ms >= updated_at_ms_ && now_ms - updated_at_ms_ >= kCompanionStaleAfterMs);
}

CodexAction parse_codex_action(std::string_view value) {
  if (value == "select_next") return CodexAction::select_next_session;
  if (value == "select_previous") return CodexAction::select_previous_session;
  if (value == "new") return CodexAction::new_session;
  if (value == "interrupt") return CodexAction::interrupt;
  if (value == "approve") return CodexAction::approve;
  if (value == "reject") return CodexAction::reject;
  if (value == "provide_input") return CodexAction::provide_input;
  return CodexAction::none;
}

std::string_view codex_action_name(CodexAction action) {
  switch (action) {
    case CodexAction::select_next_session: return "select_next";
    case CodexAction::select_previous_session: return "select_previous";
    case CodexAction::new_session: return "new";
    case CodexAction::interrupt: return "interrupt";
    case CodexAction::approve: return "approve";
    case CodexAction::reject: return "reject";
    case CodexAction::provide_input: return "provide_input";
    case CodexAction::none: return "none";
  }
  return "none";
}

PendingAction CompanionProtocol::poll(uint64_t now) {
  if (pending_.action != CodexAction::none &&
      (now >= pending_.expires || resync_ || stale(now))) {
    pending_ = {};
    outcome_ = "EXPIRED";
  }
  pending_.refresh = needs_snapshot(now);
  return pending_;
}

bool CompanionProtocol::queue(CodexAction action, uint64_t now, uint32_t id) {
  if (poll(now).action != CodexAction::none) {
    outcome_ = "BUSY";
    return false;
  }
  if (!id || action == CodexAction::none || resync_ || stale(now) ||
      snapshot_.instance_id.empty() || snapshot_.session_id.empty()) {
    outcome_ = "NO TARGET";
    return false;
  }
  pending_ = {action, id, snapshot_.instance_id, snapshot_.sequence, now + 8000, false};
  outcome_ = "PENDING";
  return true;
}
