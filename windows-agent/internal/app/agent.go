package app

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"time"

	"github.com/cardputer/codex-companion/windows-agent/internal/codex"
	"github.com/cardputer/codex-companion/windows-agent/internal/device"
	"github.com/cardputer/codex-companion/windows-agent/internal/pet"
)

type DeviceClient interface {
	Heartbeat(context.Context) (device.ActionEnvelope, error)
	PostStatus(context.Context, any) error
}

type CodexClient interface {
	Snapshot(context.Context) (codex.Snapshot, error)
	Perform(context.Context, string) error
}

type PetSynchronizer interface {
	Synchronize(context.Context) pet.Result
}

type Agent struct {
	instance        string
	ack             uint32
	success         bool
	force           bool
	device          DeviceClient
	codex           CodexClient
	migratePairing  func(string, uint32) error
	lastPINRevision uint32
	lastSnapshot    *codex.Snapshot
	wireSequence    uint64
	petSynchronizer PetSynchronizer
	petResult       pet.Result
	nextPetSync     time.Time
	now             func() time.Time
}

func NewAgent(deviceClient DeviceClient, codexClient CodexClient) *Agent {
	var nonce [16]byte
	rand.Read(nonce[:])
	return &Agent{
		instance: hex.EncodeToString(nonce[:]),
		device:   deviceClient,
		codex:    codexClient,
		now:      time.Now,
	}
}

func (agent *Agent) SetPetSynchronizer(synchronizer PetSynchronizer) {
	agent.petSynchronizer = synchronizer
	agent.nextPetSync = time.Time{}
}

func (agent *Agent) SetPairingMigrationHandler(
	revision uint32,
	handler func(string, uint32) error,
) {
	agent.lastPINRevision = revision
	agent.migratePairing = handler
}

func (agent *Agent) Step(ctx context.Context) error {
	petAttemptedThisStep := agent.synchronizePetIfDue(ctx)
	started := agent.now()
	action, err := agent.device.Heartbeat(ctx)
	if err != nil {
		return err
	}
	if action.NextPairing != "" && action.PINRevision > agent.lastPINRevision &&
		agent.migratePairing != nil {
		if err := agent.migratePairing(
			action.NextPairing,
			action.PINRevision,
		); err != nil {
			return err
		}
		agent.lastPINRevision = action.PINRevision
	}
	agent.handle(ctx, action, agent.now().Sub(started))
	if action.NeedsSnapshot {
		agent.force = true
		if !petAttemptedThisStep {
			agent.synchronizePet(ctx)
		}
	}
	snapshot, err := agent.codex.Snapshot(ctx)
	if err != nil {
		return err
	}
	snapshot.PetID = agent.petResult.PetID
	snapshot.PetDigest = agent.petResult.Digest
	if !agent.force && agent.lastSnapshot != nil &&
		snapshot.SameContent(*agent.lastSnapshot) {
		return nil
	}
	agent.wireSequence++
	snapshot.Sequence = agent.wireSequence
	snapshot.InstanceID = agent.instance
	snapshot.ActionAck, snapshot.ActionOK = agent.ack, agent.success
	agent.force = true
	if err := agent.device.PostStatus(ctx, snapshot); err != nil {
		return err
	}
	agent.force = false
	posted := snapshot
	agent.lastSnapshot = &posted
	return nil
}

func (agent *Agent) synchronizePetIfDue(ctx context.Context) bool {
	if agent.petSynchronizer == nil {
		return false
	}
	now := agent.now()
	if !agent.nextPetSync.IsZero() && now.Before(agent.nextPetSync) {
		return false
	}
	agent.synchronizePet(ctx)
	return true
}

func (agent *Agent) synchronizePet(ctx context.Context) {
	if agent.petSynchronizer == nil {
		return
	}
	agent.petResult = agent.petSynchronizer.Synchronize(ctx)
	delay := 30 * time.Second
	if agent.petResult.ErrorCode != "" {
		delay = 5 * time.Second
	}
	agent.nextPetSync = agent.now().Add(delay)
}

func (agent *Agent) handle(ctx context.Context, action device.ActionEnvelope, elapsed time.Duration) {
	navigation := action.Action == "select_next" || action.Action == "select_previous"
	if action.Action == "" || action.Action == "none" {
		return
	}
	if action.InstanceID == "" && navigation {
		_ = agent.codex.Perform(ctx, action.Action)
		return
	}
	agent.force = true
	if action.Sequence == 0 || action.Sequence == agent.ack {
		return
	}
	agent.ack, agent.success = action.Sequence, false
	if agent.lastSnapshot == nil || action.InstanceID != agent.instance ||
		action.TargetSequence != agent.lastSnapshot.Sequence ||
		action.RemainingMS < 1 || action.RemainingMS > 8000 ||
		elapsed >= time.Duration(action.RemainingMS)*time.Millisecond {
		return
	}
	if navigation {
		agent.success = agent.codex.Perform(ctx, action.Action) == nil
	} else if adapter, ok := agent.codex.(interface {
		PerformBound(context.Context, string, codex.Snapshot) error
	}); ok {
		limited, cancel := context.WithTimeout(ctx, time.Duration(action.RemainingMS)*time.Millisecond-elapsed)
		defer cancel()
		agent.success = adapter.PerformBound(limited, action.Action, *agent.lastSnapshot) == nil
	}
}
