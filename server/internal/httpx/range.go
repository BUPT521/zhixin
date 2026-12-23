package httpx

import (
	"strconv"
	"strings"
)

// ByteRange represents a single inclusive HTTP byte range [Start, End].
type ByteRange struct {
	Start int64
	End   int64
}

// Length returns the number of bytes covered by the range.
func (r ByteRange) Length() int64 { return r.End - r.Start + 1 }

// ParseByteRange parses a single RFC 9110 Range header for a resource of totalSize bytes.
// When present is false, the caller should serve the full 200 response (including when
// the header is absent or uses multi-range/unsupported units). When present is true and
// valid is false, the caller should respond with 416 Range Not Satisfiable.
func ParseByteRange(header string, totalSize int64) (rng ByteRange, present, valid bool) {
	header = strings.TrimSpace(header)
	if header == "" {
		return ByteRange{}, false, false
	}
	unit, spec, ok := strings.Cut(header, "=")
	if !ok || !strings.EqualFold(strings.TrimSpace(unit), "bytes") {
		return ByteRange{}, false, false
	}
	spec = strings.TrimSpace(spec)
	if spec == "" || strings.Contains(spec, ",") {
		return ByteRange{}, false, false
	}
	if totalSize <= 0 {
		return ByteRange{}, true, false
	}
	startStr, endStr, ok := strings.Cut(spec, "-")
	if !ok {
		return ByteRange{}, true, false
	}
	startStr = strings.TrimSpace(startStr)
	endStr = strings.TrimSpace(endStr)
	if startStr == "" {
		// Suffix range: bytes=-N
		if endStr == "" {
			return ByteRange{}, true, false
		}
		suffix, err := strconv.ParseInt(endStr, 10, 64)
		if err != nil || suffix <= 0 {
			return ByteRange{}, true, false
		}
		if suffix >= totalSize {
			return ByteRange{Start: 0, End: totalSize - 1}, true, true
		}
		return ByteRange{Start: totalSize - suffix, End: totalSize - 1}, true, true
	}
	start, err := strconv.ParseInt(startStr, 10, 64)
	if err != nil || start < 0 || start >= totalSize {
		return ByteRange{}, true, false
	}
	if endStr == "" {
		return ByteRange{Start: start, End: totalSize - 1}, true, true
	}
	end, err := strconv.ParseInt(endStr, 10, 64)
	if err != nil || end < start {
		return ByteRange{}, true, false
	}
	if end >= totalSize {
		end = totalSize - 1
	}
	return ByteRange{Start: start, End: end}, true, true
}
