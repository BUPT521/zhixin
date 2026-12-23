package server

import (
	"bufio"
	"io"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// warnIfTempDirInMemory logs a warning when the upload/PDF temp directory resides
// on a memory-backed filesystem (tmpfs/ramfs), since two 512 MiB PDFs would eat RAM.
func warnIfTempDirInMemory(log *slog.Logger) {
	if log == nil {
		return
	}
	f, err := os.Open("/proc/mounts")
	if err != nil {
		return
	}
	defer f.Close()
	dir := os.TempDir()
	if abs, err := filepath.Abs(dir); err == nil {
		dir = abs
	}
	if fsType := mountFSType(f, dir); fsType == "tmpfs" || fsType == "ramfs" {
		log.Warn("temporary directory is on a memory-backed filesystem; large PDF/backup uploads may exhaust RAM",
			slog.String("temp_dir", dir),
			slog.String("fs_type", fsType),
		)
	}
}

// mountFSType parses /proc/mounts entries and returns the filesystem type of the
// longest mount point matching dir.
func mountFSType(mounts io.Reader, dir string) string {
	dir = path.Clean(filepath.ToSlash(dir))
	var bestMount, bestFS string
	scanner := bufio.NewScanner(mounts)
	for scanner.Scan() {
		fields := strings.Fields(scanner.Text())
		if len(fields) < 3 {
			continue
		}
		mount := path.Clean(strings.ReplaceAll(fields[1], `\040`, " "))
		if mount != "/" && !strings.HasPrefix(dir, mount+"/") && dir != mount {
			continue
		}
		if len(mount) >= len(bestMount) {
			bestMount = mount
			bestFS = fields[2]
		}
	}
	return bestFS
}
