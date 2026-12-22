package main

import (
	"bytes"
	"encoding/json"
	"io"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// TestReportLegacyCountProviderKeysFailure 核对统计来源密钥版本查询失败时返回错误，
// 且不输出半截 JSON。
func TestReportLegacyCountProviderKeysFailure(t *testing.T) {
	f := pgtest.New(t)
	if _, err := f.SQL.Exec(t.Context(), `DROP TABLE llm_provider CASCADE`); err != nil {
		t.Fatalf("drop llm_provider: %v", err)
	}
	var buf bytes.Buffer
	err := reportLegacy(t.Context(), f.DB, config.Config{}, &buf)
	if err == nil || !strings.Contains(err.Error(), "count provider keys") {
		t.Fatalf("来源密钥统计查询失败时应返回错误，得到 %v", err)
	}
	if buf.Len() != 0 {
		t.Fatalf("失败时不应输出统计：%s", buf.String())
	}
}

// TestReencryptProviderKeysWriteAndVerifyFailures 用数据库触发器覆盖重加密循环里的
// 更新报错、条件更新零行、写后重读失败、写后解密/明文核对失败，以及统计写出失败。
func TestReencryptProviderKeysWriteAndVerifyFailures(t *testing.T) {
	oldKey, newKey := testKey(1), testKey(2)
	const (
		providerID = "p-trig"
		baseURL    = "https://trig.test"
		plain      = "sk-trig-secret"
	)
	newBox, err := config.New(newKey)
	if err != nil {
		t.Fatalf("new box: %v", err)
	}
	otherSealed, err := newBox.Seal("sk-other-value", llmproxy.KeyAAD(providerID, baseURL))
	if err != nil {
		t.Fatalf("seal other: %v", err)
	}

	cases := []struct {
		name        string
		triggerSQL  string
		wantFailure string
	}{
		{
			name: "更新报错",
			triggerSQL: `
				CREATE FUNCTION fail_update() RETURNS trigger LANGUAGE plpgsql AS $$
				BEGIN
					RAISE EXCEPTION 'simulated write error';
				END;
				$$;
				CREATE TRIGGER trg_fail_update BEFORE UPDATE ON llm_provider
				FOR EACH ROW EXECUTE FUNCTION fail_update();`,
			wantFailure: "update failed:",
		},
		{
			name: "条件更新零行",
			triggerSQL: `
				CREATE FUNCTION skip_update() RETURNS trigger LANGUAGE plpgsql AS $$
				BEGIN
					RETURN NULL;
				END;
				$$;
				CREATE TRIGGER trg_skip_update BEFORE UPDATE ON llm_provider
				FOR EACH ROW EXECUTE FUNCTION skip_update();`,
			wantFailure: "ciphertext changed during reencryption",
		},
		{
			name: "写后重读失败",
			triggerSQL: `
				CREATE FUNCTION drop_after_update() RETURNS trigger LANGUAGE plpgsql AS $$
				BEGIN
					DELETE FROM llm_provider WHERE id = NEW.id;
					RETURN NEW;
				END;
				$$;
				CREATE TRIGGER trg_drop_after_update AFTER UPDATE ON llm_provider
				FOR EACH ROW EXECUTE FUNCTION drop_after_update();`,
			wantFailure: "reread after update failed:",
		},
		{
			name: "写后解密失败",
			triggerSQL: `
				CREATE FUNCTION corrupt_update() RETURNS trigger LANGUAGE plpgsql AS $$
				BEGIN
					NEW.api_key_sealed := 'v2:corrupted';
					RETURN NEW;
				END;
				$$;
				CREATE TRIGGER trg_corrupt_update BEFORE UPDATE ON llm_provider
				FOR EACH ROW EXECUTE FUNCTION corrupt_update();`,
			wantFailure: "verification after update failed",
		},
		{
			name: "写后明文不一致",
			triggerSQL: `
				CREATE FUNCTION swap_update() RETURNS trigger LANGUAGE plpgsql AS $$
				BEGIN
					NEW.api_key_sealed := '` + otherSealed + `';
					RETURN NEW;
				END;
				$$;
				CREATE TRIGGER trg_swap_update BEFORE UPDATE ON llm_provider
				FOR EACH ROW EXECUTE FUNCTION swap_update();`,
			wantFailure: "verification after update failed",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := pgtest.New(t)
			orig := legacyV1Seal(t, oldKey, plain, llmproxy.KeyAAD(providerID, baseURL))
			putProvider(t, f, providerID, baseURL, orig)
			if _, err := f.SQL.Exec(t.Context(), tc.triggerSQL); err != nil {
				t.Fatalf("install trigger: %v", err)
			}
			cfg := config.Config{SecretKey: newKey, SecretKeyPrevious: oldKey}
			var buf bytes.Buffer
			err := reencryptProviderKeys(t.Context(), f.DB, cfg, &buf)
			if err == nil || !strings.Contains(err.Error(), "1 of 1 providers failed") {
				t.Fatalf("应返回失败汇总错误，得到 %v", err)
			}
			var report reencryptReport
			if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
				t.Fatalf("decode report: %v (%s)", err, buf.String())
			}
			if report.Scanned != 1 || report.Reencrypted != 0 || report.Failed != 1 ||
				len(report.Failures) != 1 || !strings.Contains(report.Failures[0], providerID+": "+tc.wantFailure) {
				t.Fatalf("失败统计不对：%+v", report)
			}
			if strings.Contains(buf.String(), plain) {
				t.Fatalf("失败统计不应泄露明文：%s", buf.String())
			}
		})
	}

	t.Run("输出统计失败", func(t *testing.T) {
		f := pgtest.New(t)
		cfg := config.Config{SecretKey: newKey}
		err := reencryptProviderKeys(t.Context(), f.DB, cfg, failWriter{})
		if err == nil || !strings.Contains(err.Error(), "broken writer") {
			t.Fatalf("统计写不出去时应返回错误，得到 %v", err)
		}
		// 传 io.Discard 时空表应正常返回。
		if err := reencryptProviderKeys(t.Context(), f.DB, cfg, io.Discard); err != nil {
			t.Fatalf("空表重加密不应报错：%v", err)
		}
	})
}
