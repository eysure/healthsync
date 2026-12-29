CREATE TABLE clinical_attachments (
  user_id       uuid        NOT NULL,
  record_uuid   uuid        NOT NULL,
  uuid          uuid        NOT NULL,
  name          text        NOT NULL,
  content_type  text        NOT NULL,
  data          bytea       NOT NULL,
  first_seen_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, record_uuid, uuid),
  FOREIGN KEY (user_id, record_uuid) REFERENCES clinical_records (user_id, uuid) ON DELETE CASCADE
);
