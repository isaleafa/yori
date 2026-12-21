package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAppDistAndReleaseAPI(t *testing.T) {
	dir := t.TempDir()
	ipaBytes := []byte("fake-ipa-zip-payload")
	if err := os.WriteFile(filepath.Join(dir, "Yori-v2.8.5.ipa"), ipaBytes, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "icon.png"), []byte{0x89, 'P', 'N', 'G'}, 0o644); err != nil {
		t.Fatal(err)
	}
	manifest := releaseManifest{
		Name:             "Yori Private Releases",
		Identifier:       "com.example.yori.source",
		Subtitle:         "私有更新源",
		Description:      "Yori iOS 私有分发",
		TintColor:        "#1d8a56",
		DeveloperName:    "Yori Self-Hosted",
		AppName:          "Yori",
		BundleIdentifier: "com.example.yori",
		AppSubtitle:      "短信与播报",
		AppDescription:   "Yori 客户端",
		Versions: []releaseVersion{
			{
				Version:              "2.8.5",
				BuildVersion:         "49",
				Date:                 "2026-12-19T16:10:00Z",
				LocalizedDescription: "支持 SideStore 私有源一键更新",
				File:                 "Yori-v2.8.5.ipa",
				Size:                 int64(len(ipaBytes)),
				SHA256:               "abcdef0123456789",
				MinOSVersion:         "17.0",
			},
		},
	}
	raw, _ := json.Marshal(manifest)
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), raw, 0o644); err != nil {
		t.Fatal(err)
	}

	db, err := openDB(filepath.Join(dir, "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()

	token := "0123456789abcdef0123456789abcdef"
	s := &service{
		db:           db,
		admin:        "admin-secret-token-123456",
		appDistToken: token,
		releasesDir:  dir,
		publicOrigin: "https://yori.example.com:19443",
	}
	handler := s.routes()

	// 1. Wrong or missing token / invalid filename -> 404
	for _, path := range []string{
		"/app/wrong-token-1234567890/source.json",
		"/app/" + token + "/manifest.json",
		"/app/" + token + "/..%2Fsecret",
		"/app/" + token + "/not-found.ipa",
	} {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusNotFound {
			t.Fatalf("GET %s = %d, want 404", path, rec.Code)
		}
	}

	// 2. Valid source.json matches SideStore schema
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/app/"+token+"/source.json", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET source.json = %d, want 200", rec.Code)
	}
	var src sideStoreSource
	if err := json.Unmarshal(rec.Body.Bytes(), &src); err != nil {
		t.Fatalf("decode source.json: %v", err)
	}
	if len(src.Apps) != 1 || src.Apps[0].BundleIdentifier != "com.example.yori" {
		t.Fatalf("unexpected apps: %+v", src.Apps)
	}
	if src.Apps[0].Version != "2.8.5" || len(src.Apps[0].Versions) != 1 {
		t.Fatalf("unexpected versions: %+v", src.Apps[0])
	}
	wantDL := "https://yori.example.com:19443/app/" + token + "/Yori-v2.8.5.ipa"
	if src.Apps[0].DownloadURL != wantDL || src.Apps[0].Versions[0].DownloadURL != wantDL {
		t.Fatalf("downloadURL = %q, want %q", src.Apps[0].DownloadURL, wantDL)
	}

	// 3. Valid IPA download
	ipaRec := httptest.NewRecorder()
	handler.ServeHTTP(ipaRec, httptest.NewRequest(http.MethodGet, "/app/"+token+"/Yori-v2.8.5.ipa", nil))
	if ipaRec.Code != http.StatusOK || ipaRec.Body.String() != string(ipaBytes) {
		t.Fatalf("GET ipa = %d %q", ipaRec.Code, ipaRec.Body.String())
	}

	// 4. Authenticated /api/app/release
	unauthRec := httptest.NewRecorder()
	handler.ServeHTTP(unauthRec, httptest.NewRequest(http.MethodGet, "/api/app/release", nil))
	if unauthRec.Code != http.StatusUnauthorized {
		t.Fatalf("unauth /api/app/release = %d, want 401", unauthRec.Code)
	}

	authReq := httptest.NewRequest(http.MethodGet, "/api/app/release", nil)
	authReq.Header.Set("Authorization", "Bearer "+s.admin)
	authRec := httptest.NewRecorder()
	handler.ServeHTTP(authRec, authReq)
	if authRec.Code != http.StatusOK {
		t.Fatalf("auth /api/app/release = %d, want 200", authRec.Code)
	}
	var rel map[string]any
	if err := json.Unmarshal(authRec.Body.Bytes(), &rel); err != nil {
		t.Fatal(err)
	}
	if rel["available"] != true || rel["version"] != "2.8.5" || rel["build_version"] != "49" {
		t.Fatalf("unexpected release response: %+v", rel)
	}
	if !strings.HasPrefix(rel["sidestore_install_url"].(string), "sidestore://install?url=https%3A%2F%2F") {
		t.Fatalf("bad sidestore_install_url: %v", rel["sidestore_install_url"])
	}
	if !strings.HasPrefix(rel["sidestore_source_url"].(string), "sidestore://source?url=https%3A%2F%2F") {
		t.Fatalf("bad sidestore_source_url: %v", rel["sidestore_source_url"])
	}

	// 5. Reject symlink IPA & hide versions whose IPA file is missing
	if err := os.Symlink(filepath.Join(dir, "Yori-v2.8.5.ipa"), filepath.Join(dir, "link.ipa")); err != nil {
		t.Fatal(err)
	}
	symRec := httptest.NewRecorder()
	handler.ServeHTTP(symRec, httptest.NewRequest(http.MethodGet, "/app/"+token+"/link.ipa", nil))
	if symRec.Code != http.StatusNotFound {
		t.Fatalf("GET symlink ipa = %d, want 404", symRec.Code)
	}
	if err := os.Remove(filepath.Join(dir, "Yori-v2.8.5.ipa")); err != nil {
		t.Fatal(err)
	}
	missingRec := httptest.NewRecorder()
	missingReq := httptest.NewRequest(http.MethodGet, "/api/app/release", nil)
	missingReq.Header.Set("Authorization", "Bearer "+s.admin)
	handler.ServeHTTP(missingRec, missingReq)
	var missingRel map[string]any
	_ = json.Unmarshal(missingRec.Body.Bytes(), &missingRel)
	if missingRel["available"] != false {
		t.Fatalf("expected available=false when IPA missing, got %+v", missingRel)
	}

	// 6. Disabled distribution (empty token) -> available=false & 404
	disabled := &service{db: db, admin: s.admin, releasesDir: dir}
	dh := disabled.routes()
	dReq := httptest.NewRequest(http.MethodGet, "/api/app/release", nil)
	dReq.Header.Set("Authorization", "Bearer "+s.admin)
	dRec := httptest.NewRecorder()
	dh.ServeHTTP(dRec, dReq)
	var dRel map[string]any
	_ = json.Unmarshal(dRec.Body.Bytes(), &dRel)
	if dRel["available"] != false {
		t.Fatalf("expected available=false when token unset, got %+v", dRel)
	}
}
