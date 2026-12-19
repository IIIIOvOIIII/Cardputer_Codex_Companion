package app

import (
	"context"
	"testing"
	"time"

	"github.com/cardputer/codex-companion/windows-agent/internal/codex"
	"github.com/cardputer/codex-companion/windows-agent/internal/device"
	"github.com/cardputer/codex-companion/windows-agent/internal/pet"
)

func TestAgentExecutesActionAndPostsChangedOrRequestedSnapshot(t *testing.T) {
	fast := true
	machine := &fakeCodex{
		snapshot: codex.Snapshot{
			Type:          "snapshot",
			SessionID:     "thread-1",
			Title:         "Cardputer",
			CWD:           `C:\work`,
			State:         "active",
			PetState:      "working",
			Model:         "gpt-5.6",
			ThinkingLevel: "high",
			Fast:          &fast,
		},
	}
	deviceClient := &fakeDevice{
		actions: []device.ActionEnvelope{
			{Sequence: 1, Action: "select_next", NeedsSnapshot: true},
			{Sequence: 2, Action: "none", NeedsSnapshot: false},
		},
	}
	agent := NewAgent(deviceClient, machine)
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(machine.actions) != 1 || machine.actions[0] != "select_next" {
		t.Fatalf("actions were not routed: %#v", machine.actions)
	}
	if len(deviceClient.snapshots) != 1 ||
		deviceClient.snapshots[0].Sequence != 1 {
		t.Fatalf("snapshot deduplication mismatch: %#v", deviceClient.snapshots)
	}
}

func TestAgentPersistsNewerPairingMigrationBeforeNextHeartbeat(t *testing.T) {
	machine := &fakeCodex{
		snapshot: codex.Snapshot{
			Type: "snapshot", Title: "NO ACTIVE CODEX", CWD: "-",
			State: "offline", PetState: "waiting",
		},
	}
	deviceClient := &fakeDevice{
		actions: []device.ActionEnvelope{{
			Action: "none", NextPairing: "87654321", PINRevision: 8,
		}},
	}
	agent := NewAgent(deviceClient, machine)
	var migrated string
	var revision uint32
	agent.SetPairingMigrationHandler(7, func(next string, nextRevision uint32) error {
		migrated = next
		revision = nextRevision
		return nil
	})
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	if migrated != "87654321" || revision != 8 {
		t.Fatalf("pairing migration mismatch: %q %d", migrated, revision)
	}
}

func TestAgentSynchronizesPetOnThirtySecondCadence(t *testing.T) {
	machine := &fakeCodex{
		snapshot: codex.Snapshot{
			Type: "snapshot", Title: "NO ACTIVE CODEX", CWD: "-",
			State: "offline", PetState: "waiting",
		},
	}
	deviceClient := &fakeDevice{
		actions: []device.ActionEnvelope{
			{Action: "none"},
			{Action: "none"},
			{Action: "none"},
		},
	}
	synchronizer := &fakePetSynchronizer{
		result: pet.Result{PetID: "rocky", Digest: "digest"},
	}
	agent := NewAgent(deviceClient, machine)
	agent.SetPetSynchronizer(synchronizer)
	now := time.Unix(1_000, 0)
	agent.now = func() time.Time { return now }
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	now = now.Add(29 * time.Second)
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Second)
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	if synchronizer.calls != 2 {
		t.Fatalf("pet cadence mismatch: %d", synchronizer.calls)
	}
	if deviceClient.snapshots[0].PetID != "rocky" ||
		deviceClient.snapshots[0].PetDigest != "digest" {
		t.Fatalf("pet status missing from snapshot: %#v", deviceClient.snapshots[0])
	}
}

func TestAgentSynchronizesPetImmediatelyWhenDeviceRequestsSnapshot(t *testing.T) {
	machine := &fakeCodex{
		snapshot: codex.Snapshot{
			Type: "snapshot", Title: "NO ACTIVE CODEX", CWD: "-",
			State: "offline", PetState: "waiting",
		},
	}
	deviceClient := &fakeDevice{
		actions: []device.ActionEnvelope{
			{Action: "none"},
			{Action: "none", NeedsSnapshot: true},
		},
	}
	synchronizer := &fakePetSynchronizer{
		result: pet.Result{PetID: "rocky", Digest: "digest"},
	}
	agent := NewAgent(deviceClient, machine)
	agent.SetPetSynchronizer(synchronizer)
	now := time.Unix(1_000, 0)
	agent.now = func() time.Time { return now }

	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}
	now = now.Add(time.Second)
	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}

	if synchronizer.calls != 2 {
		t.Fatalf("snapshot request did not force pet sync: %d", synchronizer.calls)
	}
}

func TestAgentDoesNotDuplicatePetSyncWhenCadenceAndSnapshotRequestCoincide(
	t *testing.T,
) {
	machine := &fakeCodex{
		snapshot: codex.Snapshot{
			Type: "snapshot", Title: "NO ACTIVE CODEX", CWD: "-",
			State: "offline", PetState: "waiting",
		},
	}
	deviceClient := &fakeDevice{
		actions: []device.ActionEnvelope{
			{Action: "none", NeedsSnapshot: true},
		},
	}
	synchronizer := &fakePetSynchronizer{
		result: pet.Result{PetID: "rocky", Digest: "digest"},
	}
	agent := NewAgent(deviceClient, machine)
	agent.SetPetSynchronizer(synchronizer)
	agent.now = func() time.Time { return time.Unix(1_000, 0) }

	if err := agent.Step(context.Background()); err != nil {
		t.Fatal(err)
	}

	if synchronizer.calls != 1 {
		t.Fatalf("pet sync was duplicated: %d", synchronizer.calls)
	}
}

type fakeDevice struct {
	actions   []device.ActionEnvelope
	snapshots []codex.Snapshot
}

func (client *fakeDevice) Heartbeat(context.Context) (device.ActionEnvelope, error) {
	action := client.actions[0]
	client.actions = client.actions[1:]
	return action, nil
}

func (client *fakeDevice) PostStatus(_ context.Context, snapshot any) error {
	client.snapshots = append(client.snapshots, snapshot.(codex.Snapshot))
	return nil
}

type fakeCodex struct {
	snapshot codex.Snapshot
	actions  []string
}

type fakePetSynchronizer struct {
	result pet.Result
	calls  int
}

func (sync *fakePetSynchronizer) Synchronize(context.Context) pet.Result {
	sync.calls++
	return sync.result
}

func (machine *fakeCodex) Snapshot(context.Context) (codex.Snapshot, error) {
	return machine.snapshot, nil
}

func (machine *fakeCodex) Perform(_ context.Context, action string) error {
	machine.actions = append(machine.actions, action)
	return nil
}

type boundMachine struct{ fakeCodex }

func (machine *boundMachine) PerformBound(ctx context.Context, action string, target codex.Snapshot) error {
	if target.SessionID != "A" {
		panic("wrong target")
	}
	return machine.Perform(ctx, action)
}
func TestBoundDelivery(t *testing.T) {
	machine := &boundMachine{}
	agent := NewAgent(&fakeDevice{}, machine)
	agent.lastSnapshot = &codex.Snapshot{Sequence: 9, SessionID: "A"}
	action := device.ActionEnvelope{Action: "approve", InstanceID: agent.instance, TargetSequence: 9, Sequence: 4, RemainingMS: 400}
	agent.handle(context.Background(), action, time.Millisecond)
	agent.handle(context.Background(), action, time.Millisecond)
	if !agent.success || agent.ack != 4 || len(machine.actions) != 1 {
		t.Fatal("duplicate or lost receipt")
	}
	for i := 0; i < 3; i++ {
		expired := action
		expired.Sequence += uint32(i + 1)
		switch i {
		case 0:
			expired.InstanceID = "old"
		case 1:
			expired.TargetSequence--
		case 2:
			expired.RemainingMS = 1
		}
		agent.handle(context.Background(), expired, time.Millisecond)
		if agent.success || len(machine.actions) != 1 {
			t.Fatal("invalid target accepted")
		}
	}
}
