//go:build !linux

package server

import "log/slog"

func warnIfTempDirLow(*slog.Logger, int64) {}
