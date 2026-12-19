package main

import (
	"encoding/json"
	"github.com/cardputer/codex-companion/windows-agent/internal/codex"
	"os"
)

func main() {
	var f struct{ Snapshot codex.Snapshot }
	data, err := os.ReadFile("../protocol/product-v2/fixtures/delivery.json")
	if err != nil || json.Unmarshal(data, &f) != nil {
		panic("invalid fixture")
	}
	f.Snapshot.InstanceID = "win"
	for _, n := range []uint64{1, 3, 4} {
		f.Snapshot.Sequence = n
		if n == 4 {
			f.Snapshot.ActionAck = 41
			f.Snapshot.ActionOK = true
		}
		if json.NewEncoder(os.Stdout).Encode(f.Snapshot) != nil {
			panic("encoding")
		}
	}
}
