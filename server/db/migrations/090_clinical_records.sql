CREATE TABLE clinical_records (
  user_id       uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  uuid          uuid        NOT NULL,
  type          text        NOT NULL,
  display_name  text        NOT NULL,
  start_ts      timestamptz,
  source_name   text        NOT NULL,
  resource_type text,
  fhir_id       text,
  fhir_version  text,
  source_url    text,
  fhir          jsonb,
  raw           bytea,
  first_seen_at timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, uuid)
);
CREATE INDEX clinical_records_type_start_idx ON clinical_records (user_id, type, start_ts DESC);

COMMENT ON COLUMN clinical_records.raw IS 'FHIR bytes exactly as HealthKit returned them; fhir is null when they do not parse as jsonb';

CREATE VIEW clinical_lab_results WITH (security_invoker = true) AS
SELECT DISTINCT ON (user_id, source_name, coalesce(fhir_id, uuid::text))
  user_id, uuid, display_name, source_name,
  coalesce(fhir->>'effectiveDateTime', fhir->>'issued') AS collected_at,
  coalesce(fhir #>> '{valueQuantity,value}', fhir->>'valueString', fhir #>> '{valueCodeableConcept,text}') AS value,
  fhir #>> '{valueQuantity,comparator}' AS comparator,
  fhir #>> '{valueQuantity,unit}' AS unit,
  fhir #>> '{referenceRange,0,low,value}' AS range_low,
  fhir #>> '{referenceRange,0,high,value}' AS range_high,
  fhir #>> '{referenceRange,0,text}' AS range_text,
  fhir->>'status' AS status
FROM clinical_records
WHERE type = 'HKClinicalTypeIdentifierLabResultRecord' AND resource_type = 'Observation'
ORDER BY user_id, source_name, coalesce(fhir_id, uuid::text), updated_at DESC;
