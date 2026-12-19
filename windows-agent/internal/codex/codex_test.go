package codex

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestJSONRPCProcessCorrelatesResponsesAndIgnoresMalformedEvents(t *testing.T) {
	process := NewProcessWithCommand(helperCommand(t, false))
	process.RetryDelay = func(int) time.Duration { return 0 }
	t.Cleanup(func() { _ = process.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := process.Start(ctx); err != nil {
		t.Fatal(err)
	}
	result, err := process.Request(ctx, "test/echo", map[string]any{"value": "ready"})
	if err != nil {
		t.Fatal(err)
	}
	if result["value"] != "ready" {
		t.Fatalf("response correlation failed: %#v", result)
	}
	if err := process.Close(); err != nil {
		t.Fatal(err)
	}
	if process.Running() {
		t.Fatal("process remained running after close")
	}
}

func TestJSONRPCProcessRestartsWithBoundedBackoff(t *testing.T) {
	var starts atomic.Int32
	factory := func() *exec.Cmd {
		exitEarly := starts.Add(1) == 1
		return helperCommand(t, exitEarly)()
	}
	process := NewProcessWithCommand(factory)
	process.Attempts = 2
	process.RetryDelay = func(int) time.Duration { return 0 }
	t.Cleanup(func() { _ = process.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := process.Start(ctx); err != nil {
		t.Fatal(err)
	}
	if starts.Load() != 2 {
		t.Fatalf("restart count mismatch: %d", starts.Load())
	}
}

func TestTelemetryPrefersTurnContextAndOmitsUnavailableLimits(t *testing.T) {
	rollout := filepath.Join(t.TempDir(), "rollout.jsonl")
	content := strings.Join([]string{
		`{"type":"turn_context","payload":{"model":"old","effort":"low"}}`,
		`not-json`,
		`{"type":"turn_context","payload":{"model":"gpt-5.6","effort":"high"}}`,
	}, "\n") + "\n"
	if err := os.WriteFile(rollout, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	rpc := &fakeRPC{
		results: map[string]map[string]any{
			"config/read": {
				"config": map[string]any{
					"model":                  "fallback",
					"model_reasoning_effort": "medium",
					"service_tier":           "priority",
				},
			},
			"account/rateLimits/read": {
				"rateLimitsByLimitId": map[string]any{
					"codex": map[string]any{
						"limitId": "codex",
						"primary": map[string]any{
							"windowDurationMins": 300,
							"usedPercent":        38,
						},
					},
				},
			},
		},
	}
	reader := NewTelemetryReader(rpc)
	telemetry, err := reader.Read(
		context.Background(),
		map[string]any{"path": rollout},
		time.Unix(1_000, 0),
	)
	if err != nil {
		t.Fatal(err)
	}
	if telemetry.Model != "gpt-5.6" || telemetry.ThinkingLevel != "high" ||
		!telemetry.Fast {
		t.Fatalf("telemetry mismatch: %#v", telemetry)
	}
	if len(telemetry.Limits) != 1 || telemetry.Limits[0].Window != "5h" {
		t.Fatalf("classified limits mismatch: %#v", telemetry.Limits)
	}

	rpc.errors = map[string]error{
		"account/rateLimits/read": fmt.Errorf("temporarily unavailable"),
	}
	fresh := NewTelemetryReader(rpc)
	withoutLimits, err := fresh.Read(
		context.Background(),
		map[string]any{"path": rollout},
		time.Unix(2_000, 0),
	)
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := json.Marshal(withoutLimits)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(encoded), `"limits"`) {
		t.Fatalf("unavailable limits were serialized: %s", encoded)
	}
}

func TestTelemetrySkipsOversizedRolloutEvent(t *testing.T) {
	rollout := filepath.Join(t.TempDir(), "oversized.jsonl")
	content := strings.Repeat("x", maxRPCLineBytes+1) + "\n" +
		`{"type":"turn_context","payload":{"model":"gpt-5.6","effort":"xhigh"}}` +
		"\n"
	if err := os.WriteFile(rollout, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	model, effort := latestTurnContext(rollout)
	if model != "gpt-5.6" || effort != "xhigh" {
		t.Fatalf("valid event after oversized line was lost: %q %q", model, effort)
	}
}

func TestAdapterRoutesSupportedActionsAndNormalizesActiveSession(t *testing.T) {
	rpc := &fakeRPC{
		results: map[string]map[string]any{
			"thread/list": {
				"data": []any{
					map[string]any{
						"id":   "thread-1",
						"name": "Cardputer",
						"cwd":  `C:\work`,
						"status": map[string]any{
							"type":        "active",
							"activeFlags": []any{"waitingOnApproval"},
						},
					},
				},
			},
			"config/read": {
				"config": map[string]any{
					"model":                  "gpt-5.6",
					"model_reasoning_effort": "high",
					"service_tier":           "fast",
				},
			},
			"account/rateLimits/read": {},
			"thread/read": {
				"thread": map[string]any{
					"id": "thread-1",
					"turns": []any{
						map[string]any{
							"id":     "turn-1",
							"status": "inProgress",
						},
					},
				},
			},
			"turn/interrupt": {},
		},
	}
	adapter := NewAdapter(rpc)
	snapshot, err := adapter.Snapshot(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if snapshot.SessionID != "thread-1" || snapshot.Approvals != 1 ||
		snapshot.PetState != "waiting" || snapshot.Model != "gpt-5.6" ||
		snapshot.Fast == nil || !*snapshot.Fast {
		t.Fatalf("snapshot mismatch: %#v", snapshot)
	}
	for _, action := range []string{
		"select_next", "select_previous", "none",
	} {
		if err := adapter.Perform(context.Background(), action); err != nil {
			t.Fatalf("perform %s: %v", action, err)
		}
	}
	for _, action := range []string{"interrupt", "approve", "reject"} {
		if adapter.Perform(context.Background(), action) == nil {
			t.Fatalf("unbound %s", action)
		}
		if err := adapter.PerformBound(context.Background(), action, snapshot); err != nil {
			t.Fatal(err)
		}
	}
	if rpc.approvals != 1 || rpc.rejections != 1 ||
		rpc.calls["turn/interrupt"] != 1 {
		t.Fatalf("action routing mismatch: %#v", rpc)
	}
}

type fakeRPC struct {
	results    map[string]map[string]any
	errors     map[string]error
	calls      map[string]int
	approvals  int
	rejections int
}

func (rpc *fakeRPC) Start(context.Context) error { return nil }
func (rpc *fakeRPC) Close() error                { return nil }

func (rpc *fakeRPC) Request(
	_ context.Context,
	method string,
	_ map[string]any,
) (map[string]any, error) {
	if rpc.calls == nil {
		rpc.calls = map[string]int{}
	}
	rpc.calls[method]++
	if err := rpc.errors[method]; err != nil {
		return nil, err
	}
	return rpc.results[method], nil
}

func (rpc *fakeRPC) ApprovalID(thread, turn string) string { return "request-1" }
func (rpc *fakeRPC) Respond(
	_ context.Context, thread, turn, request string,
	approved bool,
) error {
	if approved {
		rpc.approvals++
	} else {
		rpc.rejections++
	}
	return nil
}

func helperCommand(t *testing.T, exitEarly bool) func() *exec.Cmd {
	t.Helper()
	return func() *exec.Cmd {
		command := exec.Command(os.Args[0], "-test.run=TestJSONRPCHelperProcess")
		command.Env = append(
			os.Environ(),
			"CARDPUTER_JSONRPC_HELPER=1",
			fmt.Sprintf("CARDPUTER_JSONRPC_EXIT_EARLY=%t", exitEarly),
		)
		return command
	}
}

func TestJSONRPCHelperProcess(t *testing.T) {
	if os.Getenv("CARDPUTER_JSONRPC_HELPER") != "1" {
		return
	}
	scanner := bufio.NewScanner(os.Stdin)
	encoder := json.NewEncoder(os.Stdout)
	var replies []string
	for scanner.Scan() {
		var request map[string]any
		if json.Unmarshal(scanner.Bytes(), &request) != nil {
			continue
		}
		method, _ := request["method"].(string)
		if method == "" && request["result"] != nil {
			decision := objectValue(request["result"])["decision"]
			replies = append(replies, fmt.Sprintf("%T:%v:%v", request["id"], request["id"], decision))
			continue
		}
		if method == "test/approvals" {
			for thread, id := range map[string]any{"A": 17, "B": "17"} {
				_ = encoder.Encode(map[string]any{"method": "item/fileChange/requestApproval", "id": id, "params": map[string]any{"threadId": thread, "turnId": "turn"}})
			}
		}
		if method == "initialize" &&
			os.Getenv("CARDPUTER_JSONRPC_EXIT_EARLY") == "true" {
			os.Exit(7)
		}
		if method == "turn/interrupt" {
			os.Exit(9)
		}
		if request["id"] == nil {
			continue
		}
		if method == "test/echo" {
			fmt.Fprintln(os.Stdout, "not-json")
			_ = encoder.Encode(map[string]any{
				"jsonrpc": "2.0",
				"id":      999,
				"result":  map[string]any{"value": "wrong"},
			})
		}
		params, _ := request["params"].(map[string]any)
		result := map[string]any{}
		if method == "test/replies" {
			result["replies"] = replies
		}
		if method == "test/echo" {
			result["value"] = params["value"]
		}
		_ = encoder.Encode(map[string]any{
			"jsonrpc": "2.0",
			"id":      request["id"],
			"result":  result,
		})
	}
	os.Exit(0)
}

func TestManualSelectionSurvivesReorderAndFallsBackOnRemoval(t *testing.T) {
	active := map[string]any{"id": "A", "status": map[string]any{"type": "active"}}
	idle := map[string]any{"id": "B", "status": map[string]any{"type": "idle"}}
	rows := map[string]any{"data": []any{active, idle}}
	rpc := &fakeRPC{results: map[string]map[string]any{"thread/list": rows}}
	adapter := NewAdapter(rpc)
	ctx := context.Background()
	expect := func(id string) {
		t.Helper()
		value, err := adapter.Snapshot(ctx)
		if err != nil || value.SessionID != id {
			t.Fatalf("expected %s got %q (%v)", id, value.SessionID, err)
		}
	}
	expect("A")
	if err := adapter.Perform(ctx, "select_next"); err != nil {
		t.Fatal(err)
	}
	expect("B")
	rows["data"] = []any{idle, active}
	expect("B")
	rows["data"] = []any{active}
	expect("A")
}

func TestBoundActionRejectsStaleTargets(t *testing.T) {
	turn := map[string]any{"id": "t", "status": "inProgress"}
	thread := map[string]any{"id": "A", "turns": []any{turn}, "status": map[string]any{"type": "active", "activeFlags": []string{"waitingOnApproval"}}}
	rpc := &fakeRPC{results: map[string]map[string]any{"thread/list": {"data": []any{thread}}, "thread/read": {"thread": thread}}}
	adapter := NewAdapter(rpc)
	ctx := context.Background()
	snapshot, err := adapter.Snapshot(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if snapshot.TurnID != "t" || snapshot.RequestID != "request-1" {
		t.Fatalf("unbound snapshot: %#v", snapshot)
	}
	stale := snapshot
	stale.RequestID = "old"
	if adapter.PerformBound(ctx, "approve", stale) == nil {
		t.Fatal("stale approval accepted")
	}
	stale = snapshot
	stale.SessionID = "B"
	if adapter.PerformBound(ctx, "reject", stale) == nil {
		t.Fatal("wrong thread accepted")
	}
	turn["id"] = "new"
	if adapter.PerformBound(ctx, "interrupt", snapshot) == nil {
		t.Fatal("stale turn interrupted")
	}
	thread["turns"] = []any{turn, map[string]any{"id": "t", "status": "inProgress"}}
	if adapter.PerformBound(ctx, "interrupt", snapshot) == nil {
		t.Fatal("ambiguous turn interrupted")
	}
	if rpc.approvals+rpc.rejections+rpc.calls["turn/interrupt"] != 0 {
		t.Fatal("issued command to an invalid target")
	}
}

func TestApprovalHandlesAreBoundAndCleared(t *testing.T) {
	p := NewProcess("unused")
	observe := func(id, thread string) {
		t.Helper()
		if err := p.observe("item/fileChange/requestApproval", map[string]any{"id": id, "params": map[string]any{"threadId": thread, "turnId": "turn"}}); err != nil {
			t.Fatal(err)
		}
	}
	observe("1", "A")
	a := p.ApprovalID("A", "turn")
	observe("2", "B")
	if a == "" || a == p.ApprovalID("B", "turn") || a != p.ApprovalID("A", "turn") {
		t.Fatal("lost interleaved approval")
	}
	observe("3", "A")
	if p.ApprovalID("A", "turn") != "" {
		t.Fatal("ambiguous approval")
	}
	if err := p.observe("serverRequest/resolved", map[string]any{"params": map[string]any{"requestId": "3"}}); err != nil {
		t.Fatal(err)
	}
	if p.ApprovalID("A", "turn") != a {
		t.Fatal("wrong approval resolved")
	}
	if err := p.Close(); err != nil {
		t.Fatal(err)
	}
	if p.ApprovalID("A", "turn") != "" {
		t.Fatal("pending approval survived disconnect")
	}
	observe("1", "A")
	if p.ApprovalID("A", "turn") == a {
		t.Fatal("approval handle was reused")
	}
}

func TestInterruptNotReplayedWhenChildExits(t *testing.T) {
	var starts atomic.Int32
	p := NewProcessWithCommand(func() *exec.Cmd { starts.Add(1); return helperCommand(t, false)() })
	t.Cleanup(func() { _ = p.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := p.Start(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := p.Request(ctx, "turn/interrupt", nil); err == nil || starts.Load() != 1 {
		t.Fatalf("uncertain command was replayed %v (%d)", err, starts.Load())
	}
	if _, err := p.Request(ctx, "test/echo", map[string]any{"value": "recovered"}); err != nil || starts.Load() != 2 {
		t.Fatalf("read recovery %v (%d)", err, starts.Load())
	}
}

func TestRolloutCacheResumesIncompleteLineAndResetsOnRotation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "rollout")
	var tail rolloutTail
	line := func(name string) string {
		return fmt.Sprintf("{\"type\":\"turn_context\",\"payload\":{\"model\":%q}}\n", name)
	}
	check := func(want string) {
		t.Helper()
		if model, _ := tail.read(path); model != want {
			t.Fatalf("got %q want %q", model, want)
		}
	}
	first := line("before")
	second := line("after")
	if err := os.WriteFile(path, []byte(first+second[:15]), 0600); err != nil {
		t.Fatal(err)
	}
	check("before")
	check("before")
	if tail.resume != int64(len(first)) {
		t.Fatalf("resume offset %d", tail.resume)
	}
	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = file.WriteString(second[15:]); err != nil {
		t.Fatal(err)
	}
	if err = file.Close(); err != nil {
		t.Fatal(err)
	}
	check("after")
	if err = os.WriteFile(path, []byte(line("tiny")), 0600); err != nil {
		t.Fatal(err)
	}
	check("tiny")
	if err = os.Rename(path, path+".old"); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path, []byte(line("fresh-log")), 0600); err != nil {
		t.Fatal(err)
	}
	check("fresh-log")
}

func TestApprovalRoundTripPreservesOriginalRPCID(t *testing.T) {
	p := NewProcessWithCommand(helperCommand(t, false))
	t.Cleanup(func() { _ = p.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if _, err := p.Request(ctx, "test/approvals", nil); err != nil {
		t.Fatal(err)
	}
	a, b := p.ApprovalID("A", "turn"), p.ApprovalID("B", "turn")
	if a == "" || b == "" || a == b {
		t.Fatal("ambiguous approvals")
	}
	if p.Respond(ctx, "A", "turn", b, true) == nil {
		t.Fatal("crossed approvals")
	}
	if err := p.Respond(ctx, "B", "turn", b, false); err != nil {
		t.Fatal(err)
	}
	if err := p.Respond(ctx, "A", "turn", a, true); err != nil {
		t.Fatal(err)
	}
	if p.Respond(ctx, "A", "turn", a, true) == nil {
		t.Fatal("replayed approval")
	}
	result, err := p.Request(ctx, "test/replies", nil)
	if err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(stringSlice(result["replies"]), ","); got != "string:17:decline,float64:17:accept" {
		t.Fatalf("RPC replies %s", got)
	}
}
