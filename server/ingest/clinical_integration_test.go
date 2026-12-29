package main

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestIntegration_ClinicalRecords(t *testing.T) {
	url := os.Getenv("DATABASE_URL")
	if url == "" {
		t.Skip("DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, url)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	var user string
	if err := pool.QueryRow(ctx, `SELECT gen_random_uuid()::text`).Scan(&user); err != nil {
		t.Fatal(err)
	}
	server := &Server{store: NewStore(pool), log: slog.New(slog.NewTextHandler(io.Discard, nil))}

	post := func(records ...ClinicalRecord) (int, map[string]int64) {
		t.Helper()
		body, err := json.Marshal(map[string]any{"records": records})
		if err != nil {
			t.Fatal(err)
		}
		request := httptest.NewRequest(http.MethodPost, "/v1/clinical-records", strings.NewReader(string(body)))
		response := httptest.NewRecorder()
		server.handleClinicalRecords(response, request.WithContext(withPrincipal(ctx, principal{userID: user})))
		var result map[string]int64
		_ = json.Unmarshal(response.Body.Bytes(), &result)
		return response.Code, result
	}
	observation := "Observation"
	id := "obs-1"
	lab := ClinicalRecord{
		UUID: "C11C0000-0000-4000-8000-0000000000A1", Type: "HKClinicalTypeIdentifierLabResultRecord",
		DisplayName: "Testosterone, TOTAL", SourceName: "Kaiser Permanente", ResourceType: &observation, FHIRID: &id,
		FHIR: []byte(`{"resourceType":"Observation","status":"final","effectiveDateTime":"2026-12-28T19:46:00Z","valueQuantity":{"value":623,"unit":"ng/dL"},"referenceRange":[{"low":{"value":240},"high":{"value":899}}]}`),
	}
	undatedNUL := ClinicalRecord{
		UUID: "C11C0000-0000-4000-8000-0000000000A2", Type: lab.Type, DisplayName: "Narrative", SourceName: lab.SourceName,
		FHIR: []byte(`{"text":"a\u0000b"}`),
	}
	unreadable := ClinicalRecord{
		UUID: "C11C0000-0000-4000-8000-0000000000A3", Type: lab.Type, DisplayName: "Impression", SourceName: lab.SourceName,
		FHIR: []byte{0xff, 0x00, 0x7b},
	}

	if code, got := post(lab, undatedNUL, unreadable); code != 200 || got["changed"] != 3 {
		t.Fatalf("first upload: %d %v", code, got)
	}
	if code, got := post(lab, undatedNUL, unreadable); code != 200 || got["changed"] != 0 {
		t.Fatalf("repeat upload: %d %v", code, got)
	}
	lab.FHIR = []byte(strings.Replace(string(lab.FHIR), "623", "624", 1))
	if code, got := post(lab); code != 200 || got["changed"] != 1 {
		t.Fatalf("corrected result: %d %v", code, got)
	}

	var canReadView bool
	if err := pool.QueryRow(ctx, `SELECT has_table_privilege('clinical_lab_results', 'SELECT')`).Scan(&canReadView); err != nil {
		t.Fatal(err)
	}
	if canReadView {
		var value, low, high string
		if err := pool.QueryRow(ctx, `SELECT value, range_low, range_high FROM clinical_lab_results WHERE user_id = $1`, user).
			Scan(&value, &low, &high); err != nil {
			t.Fatal(err)
		}
		if value != "624" || low != "240" || high != "899" {
			t.Fatalf("lab view: %s %s %s", value, low, high)
		}
	}
	var raw []byte
	if err := pool.QueryRow(ctx, `SELECT raw FROM clinical_records WHERE user_id = $1 AND uuid = $2 AND fhir IS NULL`, user, unreadable.UUID).
		Scan(&raw); err != nil || string(raw) != string(unreadable.FHIR) {
		t.Fatalf("raw bytes: %v %v", raw, err)
	}
	lab.Attachments = []ClinicalAttachment{{
		UUID: "C11C0000-0000-4000-8000-0000000000B1", Name: "note", ContentType: "text/html", Data: []byte("<p>one</p>"),
	}}
	for _, text := range []string{"<p>one</p>", "<p>one</p>", "<p>two</p>"} {
		lab.Attachments[0].Data = []byte(text)
		if code, _ := post(lab); code != 200 {
			t.Fatalf("attachment upload: %d", code)
		}
	}
	var attachments int
	var data []byte
	if err := pool.QueryRow(ctx, `SELECT count(*), max(convert_from(data, 'UTF8'))::bytea FROM clinical_attachments WHERE user_id = $1`, user).
		Scan(&attachments, &data); err != nil || attachments != 1 || string(data) != "<p>two</p>" {
		t.Fatalf("attachment: %d %s %v", attachments, data, err)
	}
	if code, _ := post(ClinicalRecord{UUID: "nope", Type: lab.Type}); code != 400 {
		t.Fatalf("bad uuid accepted: %d", code)
	}
}
