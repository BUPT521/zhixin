package server

import (
	"log/slog"
	"os"
	"syscall"
)

func warnIfTempDirLow(log *slog.Logger, budget int64) {
	if log == nil {
		return
	}
	var fs syscall.Statfs_t
	if err := syscall.Statfs(os.TempDir(), &fs); err != nil {
		log.Warn("cannot measure temporary storage capacity")
		return
	}
	// Shared upload budget, two PDF workspaces and 1 GiB of headroom.
	need := budget + 2*((512+640)<<20) + (1 << 30)
	if free := int64(fs.Bavail) * int64(fs.Bsize); free < need {
		log.Warn("temporary storage is low", "available_bytes", free, "recommended_bytes", need)
	}
}
