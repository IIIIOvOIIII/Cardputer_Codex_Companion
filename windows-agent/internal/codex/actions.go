package codex

import (
	"context"
	"errors"
	"time"
)

var errTarget = errors.New("Codex action target unavailable or ambiguous")

type Snapshot struct {
	InstanceID    string       `json:"instance_id,omitempty"`
	ActionAck     uint32       `json:"action_ack,omitempty"`
	ActionOK      bool         `json:"action_ok,omitempty"`
	TurnID        string       `json:"turn_id,omitempty"`
	RequestID     string       `json:"request_id,omitempty"`
	Type          string       `json:"type"`
	Sequence      uint64       `json:"sequence"`
	SessionID     string       `json:"session_id"`
	Title         string       `json:"title"`
	CWD           string       `json:"cwd"`
	State         string       `json:"state"`
	Approvals     uint8        `json:"approvals"`
	Inputs        uint8        `json:"inputs"`
	PetID         string       `json:"pet_id"`
	PetDigest     string       `json:"pet_digest"`
	PetState      string       `json:"pet_state"`
	Model         string       `json:"model,omitempty"`
	ThinkingLevel string       `json:"thinking_level,omitempty"`
	Fast          *bool        `json:"fast,omitempty"`
	Limits        []LimitUsage `json:"limits,omitempty"`
}

func (snapshot Snapshot) SameContent(other Snapshot) bool {
	snapshot.InstanceID, other.InstanceID = "", ""
	snapshot.ActionAck, other.ActionAck = 0, 0
	snapshot.ActionOK, other.ActionOK = false, false
	snapshot.Sequence = 0
	other.Sequence = 0
	left, _ := snapshotContent(snapshot)
	right, _ := snapshotContent(other)
	return left == right
}

type Adapter struct {
	rpc          RPCClient
	telemetry    *TelemetryReader
	threads      []map[string]any
	selected     int
	manualThread string
	cachedTurn   turnHint
	sequence     uint64
}

type turnHint struct {
	thread, turn string
	updated      int
	expires      time.Time
}

func NewAdapter(rpc RPCClient) *Adapter {
	return &Adapter{
		rpc:       rpc,
		telemetry: NewTelemetryReader(rpc),
	}
}

func (adapter *Adapter) Start(ctx context.Context) error {
	return adapter.rpc.Start(ctx)
}

func (adapter *Adapter) Close() error {
	return adapter.rpc.Close()
}

func (adapter *Adapter) Snapshot(ctx context.Context) (Snapshot, error) {
	result, err := adapter.rpc.Request(ctx, "thread/list", map[string]any{
		"limit":         50,
		"sortKey":       "updated_at",
		"sortDirection": "desc",
	})
	if err != nil {
		return Snapshot{}, err
	}
	adapter.threads = objectSlice(result["data"])
	adapter.selected = -1
	if adapter.manualThread != "" {
		for i, thread := range adapter.threads {
			if stringValue(thread["id"]) == adapter.manualThread {
				adapter.selected = i
				break
			}
		}
	}
	if adapter.selected < 0 {
		adapter.manualThread = ""
		adapter.selected = max(0, activeThreadIndex(adapter.threads))
	}
	adapter.sequence++
	if len(adapter.threads) == 0 {
		adapter.cachedTurn = turnHint{}
		return Snapshot{
			Type:     "snapshot",
			Sequence: adapter.sequence,
			Title:    "NO ACTIVE CODEX",
			CWD:      "-",
			State:    "offline",
			PetState: "waiting",
		}, nil
	}
	thread := adapter.threads[adapter.selected]
	status := objectValue(thread["status"])
	flags := stringSlice(status["activeFlags"])
	title := stringValue(thread["name"])
	if title == "" {
		title = stringValue(thread["preview"])
	}
	if title == "" {
		title = "Codex session"
	}
	state := stringValue(status["type"])
	if state == "" {
		state = "unknown"
	}
	snapshot := Snapshot{
		Type:      "snapshot",
		Sequence:  adapter.sequence,
		SessionID: stringValue(thread["id"]),
		Title:     title,
		CWD:       stringValue(thread["cwd"]),
		State:     state,
		Approvals: boolByte(contains(flags, "waitingOnApproval")),
		Inputs:    boolByte(contains(flags, "waitingOnUserInput")),
		PetState:  resolvePetState(state, flags),
	}
	if snapshot.CWD == "" {
		snapshot.CWD = "-"
	}
	if telemetry, telemetryErr := adapter.telemetry.Read(
		ctx,
		thread,
		time.Now(),
	); telemetryErr == nil {
		snapshot.Model = telemetry.Model
		snapshot.ThinkingLevel = telemetry.ThinkingLevel
		snapshot.Fast = &telemetry.Fast
		snapshot.Limits = telemetry.Limits
	}
	if snapshot.State == "active" && snapshot.SessionID != "" {
		updated, _ := integerValue(thread["updatedAt"])
		// thread/read includes history. Commands always re-read the target before acting.
		cached := adapter.cachedTurn
		if cached.thread == snapshot.SessionID && cached.updated == updated && time.Now().Before(cached.expires) {
			snapshot.TurnID = cached.turn
		} else {
			snapshot.TurnID, _ = adapter.currentTurn(ctx, snapshot.SessionID)
			adapter.cachedTurn = turnHint{snapshot.SessionID, snapshot.TurnID, updated, time.Now().Add(10 * time.Second)}
		}
		if snapshot.Approvals == 1 && snapshot.TurnID != "" {
			snapshot.RequestID = adapter.rpc.ApprovalID(snapshot.SessionID, snapshot.TurnID)
		}
	} else {
		adapter.cachedTurn = turnHint{}
	}
	return snapshot, nil
}

func (adapter *Adapter) Perform(ctx context.Context, action string) error {
	switch action {
	case "", "none":
		return nil
	case "select_next", "select_previous":
		n := len(adapter.threads)
		if n == 0 {
			return errTarget
		}
		delta := 1
		if action == "select_previous" {
			delta = -1
		}
		adapter.selected = (adapter.selected + n + delta) % n
		adapter.manualThread = stringValue(adapter.threads[adapter.selected]["id"])
		return nil
	default:
		return errTarget
	}
}

func (adapter *Adapter) PerformBound(ctx context.Context, action string, snapshot Snapshot) error {
	adapter.cachedTurn = turnHint{}
	id := snapshot.SessionID
	if id == "" || snapshot.TurnID == "" || adapter.selected < 0 || adapter.selected >= len(adapter.threads) ||
		stringValue(adapter.threads[adapter.selected]["id"]) != id {
		return errTarget
	}
	turn, err := adapter.currentTurn(ctx, id)
	if err != nil {
		return err
	}
	if turn != snapshot.TurnID {
		return errTarget
	}
	switch action {
	case "interrupt":
		_, err = adapter.rpc.Request(ctx, "turn/interrupt", map[string]any{"threadId": id, "turnId": turn})
		return err
	case "approve", "reject":
		if snapshot.Approvals != 1 || snapshot.RequestID == "" || adapter.rpc.ApprovalID(id, turn) != snapshot.RequestID {
			return errTarget
		}
		return adapter.rpc.Respond(ctx, id, turn, snapshot.RequestID, action == "approve")
	default:
		return errTarget
	}
}

func (adapter *Adapter) currentTurn(ctx context.Context, threadID string) (string, error) {
	result, err := adapter.rpc.Request(ctx, "thread/read", map[string]any{"threadId": threadID, "includeTurns": true})
	if err != nil {
		return "", err
	}
	thread := objectValue(result["thread"])
	if stringValue(thread["id"]) != threadID {
		return "", errTarget
	}
	id := ""
	for _, turn := range objectSlice(thread["turns"]) {
		if stringValue(turn["status"]) == "inProgress" {
			if id != "" || stringValue(turn["id"]) == "" {
				return "", errTarget
			}
			id = stringValue(turn["id"])
		}
	}
	if id == "" {
		return "", errTarget
	}
	return id, nil
}

func activeThreadIndex(threads []map[string]any) int {
	for index, thread := range threads {
		if stringValue(objectValue(thread["status"])["type"]) == "active" {
			return index
		}
	}
	return -1
}

func resolvePetState(state string, flags []string) string {
	normalized := ""
	for _, character := range state {
		if character != '_' {
			normalized += string(character)
		}
	}
	switch normalized {
	case "failed", "error", "cancelled":
		return "failed"
	case "notloaded":
		return "waiting"
	case "review":
		return "review"
	case "active", "running", "inprogress":
		if contains(flags, "waitingOnApproval") ||
			contains(flags, "waitingOnUserInput") {
			return "waiting"
		}
		return "working"
	default:
		if contains(flags, "waitingOnApproval") ||
			contains(flags, "waitingOnUserInput") {
			return "waiting"
		}
		if contains(flags, "review") {
			return "review"
		}
		return "idle"
	}
}

func objectSlice(value any) []map[string]any {
	switch values := value.(type) {
	case []any:
		result := make([]map[string]any, 0, len(values))
		for _, candidate := range values {
			if object := objectValue(candidate); object != nil {
				result = append(result, object)
			}
		}
		return result
	case []map[string]any:
		return values
	default:
		return nil
	}
}

func stringSlice(value any) []string {
	switch values := value.(type) {
	case []any:
		result := make([]string, 0, len(values))
		for _, candidate := range values {
			if text, ok := candidate.(string); ok {
				result = append(result, text)
			}
		}
		return result
	case []string:
		return values
	default:
		return nil
	}
}

func contains(values []string, wanted string) bool {
	for _, value := range values {
		if value == wanted {
			return true
		}
	}
	return false
}

func boolByte(value bool) uint8 {
	if value {
		return 1
	}
	return 0
}
