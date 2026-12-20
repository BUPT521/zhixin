CREATE TABLE pdf_page_cache (
  sha256       TEXT NOT NULL,
  profile      TEXT NOT NULL,
  page_no      INTEGER NOT NULL CHECK (page_no BETWEEN 1 AND 5000),
  owner_id     TEXT NOT NULL,
  payload      BYTEA NOT NULL,
  expires_at   TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (sha256, profile, page_no),
  FOREIGN KEY (owner_id, sha256) REFERENCES attachment(user_id, sha256) ON DELETE CASCADE
);
CREATE INDEX pdf_page_cache_expiry ON pdf_page_cache (expires_at);
CREATE INDEX pdf_page_cache_owner ON pdf_page_cache (owner_id, sha256);
