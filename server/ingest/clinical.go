package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

const maxClinicalBody = 64 << 20

type ClinicalRecord struct {
	UUID         string  `json:"uuid"`
	Type         string  `json:"type"`
	DisplayName  string  `json:"displayName"`
	Start        *int64  `json:"start"`
	SourceName   string  `json:"sourceName"`
	ResourceType *string `json:"resourceType"`
	FHIRID       *string `json:"fhirID"`
	FHIRVersion  *string `json:"fhirVersion"`
	SourceURL    *string `json:"sourceURL"`
	FHIR         []byte  `json:"fhir"`
}

type clinicalStore interface {
	UpsertClinicalRecords(ctx context.Context, userID string, records []ClinicalRecord) (int64, error)
}

func (r ClinicalRecord) validate() error {
	if !isUUID(r.UUID) {
		return errors.New("record uuid is not a UUID")
	}
	if r.Type == "" {
		return errors.New("record type is required")
	}
	return nil
}

// jsonb rejects \u0000, so such a resource is kept only as raw bytes.
func (r ClinicalRecord) queryableJSON() *string {
	if !json.Valid(r.FHIR) || bytes.Contains(r.FHIR, []byte(`\u0000`)) {
		return nil
	}
	text := string(r.FHIR)
	return &text
}

func (r ClinicalRecord) startTime() *time.Time {
	if r.Start == nil {
		return nil
	}
	t := time.UnixMilli(*r.Start).UTC()
	return &t
}

func (s *Server) handleClinicalRecords(w http.ResponseWriter, r *http.Request) {
	userID, ok := readUserID(w, r)
	if !ok {
		return
	}
	store, ok := s.store.(clinicalStore)
	if !ok {
		writeJSON(w, http.StatusNotImplemented, map[string]string{"error": "clinical records unsupported"})
		return
	}
	var body struct {
		Records []ClinicalRecord `json:"records"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxClinicalBody)).Decode(&body); err != nil {
		var tooLarge *http.MaxBytesError
		status := http.StatusBadRequest
		if errors.As(err, &tooLarge) {
			status = http.StatusRequestEntityTooLarge
		}
		writeJSON(w, status, map[string]string{"error": "unreadable clinical records body"})
		return
	}
	for _, record := range body.Records {
		if err := record.validate(); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
	}
	changed, err := store.UpsertClinicalRecords(r.Context(), userID, body.Records)
	if err != nil {
		s.log.Error("clinical records failed", "records", len(body.Records), "err", err.Error())
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "clinical records failed"})
		return
	}
	s.log.Info("clinical records", "records", len(body.Records), "changed", changed)
	writeJSON(w, http.StatusOK, map[string]int64{"received": int64(len(body.Records)), "changed": changed})
}

func (s *Store) UpsertClinicalRecords(ctx context.Context, userID string, records []ClinicalRecord) (int64, error) {
	var changed int64
	err := pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		if _, err := tx.Exec(ctx, `INSERT INTO users (id) VALUES ($1) ON CONFLICT (id) DO NOTHING`, userID); err != nil {
			return err
		}
		batch := &pgx.Batch{}
		for _, r := range records {
			batch.Queue(`
				INSERT INTO clinical_records AS c (user_id, uuid, type, display_name, start_ts, source_name,
					resource_type, fhir_id, fhir_version, source_url, fhir, raw)
				VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11::text::jsonb, $12)
				ON CONFLICT (user_id, uuid) DO UPDATE SET
					type = EXCLUDED.type, display_name = EXCLUDED.display_name, start_ts = EXCLUDED.start_ts,
					source_name = EXCLUDED.source_name, resource_type = EXCLUDED.resource_type,
					fhir_id = EXCLUDED.fhir_id, fhir_version = EXCLUDED.fhir_version,
					source_url = EXCLUDED.source_url, fhir = EXCLUDED.fhir, raw = EXCLUDED.raw, updated_at = now()
				WHERE (c.raw, c.display_name, c.start_ts) IS DISTINCT FROM (EXCLUDED.raw, EXCLUDED.display_name, EXCLUDED.start_ts)`,
				userID, r.UUID, r.Type, r.DisplayName, r.startTime(), r.SourceName,
				r.ResourceType, r.FHIRID, r.FHIRVersion, r.SourceURL, r.queryableJSON(), r.FHIR,
			).Exec(func(tag pgconn.CommandTag) error {
				changed += tag.RowsAffected()
				return nil
			})
		}
		return tx.SendBatch(ctx, batch).Close()
	})
	return changed, err
}
