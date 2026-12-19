package codex

import (
	"context"
)

type RPCClient interface {
	Start(context.Context) error
	Request(context.Context, string, map[string]any) (map[string]any, error)
	ApprovalID(string, string) string
	Respond(context.Context, string, string, string, bool) error
	Close() error
}
