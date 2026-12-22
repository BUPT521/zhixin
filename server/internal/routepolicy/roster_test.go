package routepolicy

import "testing"

func TestWritesRosterMatchesReadSyncEndpoints(t *testing.T) {
	for _, pattern := range []string{
		"GET /v2/sync/state",
		"GET /v2/sync/pull",
		"GET /v1/sync/devices",
	} {
		if !WritesRoster(pattern) {
			t.Errorf("WritesRoster(%q) = false, want true", pattern)
		}
	}
	for _, pattern := range []string{
		"",
		"POST /v2/sync/push",
		"PUT /v1/sync/devices",
		"GET /v1/me",
		"GET /v1/app/releases",
	} {
		if WritesRoster(pattern) {
			t.Errorf("WritesRoster(%q) = true, want false", pattern)
		}
	}
}
