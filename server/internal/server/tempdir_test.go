package server

import (
	"strings"
	"testing"
)

func TestMountFSType(t *testing.T) {
	mounts := strings.Join([]string{
		"/dev/vda1 / ext4 rw,relatime 0 0",
		"tmpfs /tmp tmpfs rw,nosuid,nodev 0 0",
		"ramfs /mnt/ram\\040disk ramfs rw 0 0",
	}, "\n")
	cases := []struct {
		dir  string
		want string
	}{
		{"/tmp", "tmpfs"},
		{"/tmp/zhixin-pdf-123", "tmpfs"},
		{"/var/tmp", "ext4"},
		{"/mnt/ram disk/sub", "ramfs"},
	}
	for _, tc := range cases {
		if got := mountFSType(strings.NewReader(mounts), tc.dir); got != tc.want {
			t.Errorf("mountFSType(%q) = %q, want %q", tc.dir, got, tc.want)
		}
	}
}
