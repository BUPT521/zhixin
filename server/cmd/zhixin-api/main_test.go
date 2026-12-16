package main

import (
	"log/slog"
	"testing"
)

func TestCommandsRequireDatabase(t *testing.T) {
	t.Setenv("ZHIXIN_DATABASE_URL", "")
	for _, args := range [][]string{nil, {"configure-models"}, {"migrate"}} {
		if err := run(slog.Default(), args); err == nil || err.Error() != "ZHIXIN_DATABASE_URL is required" {
			t.Fatalf("run(%v): %v", args, err)
		}
	}
}
