# Product Agent Protocol v2

The authenticated LAN endpoints, first pairing, pet bundle and transfer limits follow
[v1](../product-v1/README.md). macOS and Windows persist the leaf SHA-256 at
explicit pairing. PIN rotation immediately revokes the old PIN. Pair again on
each host. No v2 endpoint returns the new PIN.

## State and delivery

Agents post a complete UTF-8 JSON snapshot to `/api/v1/companion/status` with
a new, random `instance_id` for each process and a strictly increasing positive
`sequence`. Use integers at most 2^53−1. The firmware accepts forward gaps and
a new instance. Snapshots are limited to 4096 bytes and six levels of nesting.
A successful response includes `accepted=true` and `accepted_sequence`.
On invalid input the device returns 400 or 413. A non-increasing live sequence
returns 409 and requests a full refresh. Only confirmed posts update the
sender's content cache. A failed post forces another full post with a new
sequence. The firmware requests a refresh after 12 seconds without a snapshot.
At 30 seconds the displayed state expires even if the Agent is polling.

Include `X-Companion-Protocol: 2` when polling `/api/v1/companion/action`.
One pending command is allowed. The device reports BUSY on a second tap,
returns the pending command until a receipt, expiry or superseding snapshot,
and binds it to the displayed `instance_id` and `target_sequence`. Its own
`sequence` is a nonzero 32-bit command ID. Subtract poll latency from
`remaining_ms` (maximum 8000). Resolve the target against the last confirmed
snapshot, including its thread ID, turn ID and opaque approval handle. Always
check the current turn and pending approval before responding. Never send
an unbound approval, rejection or interruption.

A repeated command ID resends its saved result without executing again.
The next full snapshot carries `action_ack` and `action_ok`. A failed or
uncertain action is never retried automatically. The device shows the outcome
on the Codex page. The ACK confirms Agent dispatch, not task completion.
The supported topology is one running Agent per device.

Old Agents can display status on v2 devices but receive no remote commands.
New Agents ignore high-impact actions from v1 devices and retain legacy
navigation and PIN migration for those devices. Upgrade both peers together.

## Profile editor

The GET response adds `profile_id`. Send it back unchanged together with
the revision to the same ID on PUT. The firmware checks both before writing.
The flash record format stays unchanged. Reload any tab left open during an upgrade.

See [wire examples](fixtures/delivery.json).
