BEGIN;
CREATE TABLE transfer_day (
  day DATE NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('upload', 'download')),
  used_bytes BIGINT NOT NULL CHECK (used_bytes >= 0),
  PRIMARY KEY (day, direction)
);

CREATE TABLE account_transfer_day (
  day DATE NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('upload', 'download')),
  user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  used_bytes BIGINT NOT NULL CHECK (used_bytes >= 0),
  PRIMARY KEY (day, direction, user_id)
);
COMMIT;
