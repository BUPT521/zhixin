package store

import "testing"

func TestMigrationsOrderedAndValid(t *testing.T) {
	migrations, err := Migrations()
	if err != nil {
		t.Fatalf("Migrations: %v", err)
	}
	if len(migrations) < 2 {
		t.Fatalf("期望至少有基线 0001 与批 5 迁移 0002，实际 %d", len(migrations))
	}
	for i, m := range migrations {
		if m.Version <= 0 || m.Name == "" || m.SQL == "" {
			t.Fatalf("迁移项不完整: %+v", m)
		}
		if i > 0 && m.Version <= migrations[i-1].Version {
			t.Fatalf("迁移版本号未严格递增: %d -> %d", migrations[i-1].Version, m.Version)
		}
	}
}
