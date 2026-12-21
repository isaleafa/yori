package main

import (
	"encoding/json"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var validIPAFileRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*\.ipa$`)

type releaseVersion struct {
	Version              string `json:"version"`
	BuildVersion         string `json:"buildVersion,omitempty"`
	Date                 string `json:"date"`
	LocalizedDescription string `json:"localizedDescription,omitempty"`
	File                 string `json:"file"`
	Size                 int64  `json:"size"`
	SHA256               string `json:"sha256,omitempty"`
	MinOSVersion         string `json:"minOSVersion,omitempty"`
}

type releaseManifest struct {
	Name             string           `json:"name"`
	Identifier       string           `json:"identifier"`
	Subtitle         string           `json:"subtitle,omitempty"`
	Description      string           `json:"description,omitempty"`
	TintColor        string           `json:"tintColor,omitempty"`
	DeveloperName    string           `json:"developerName"`
	AppName          string           `json:"appName"`
	BundleIdentifier string           `json:"bundleIdentifier"`
	AppSubtitle      string           `json:"appSubtitle,omitempty"`
	AppDescription   string           `json:"appDescription"`
	Versions         []releaseVersion `json:"versions"`
}

type sideStoreVersion struct {
	Version              string `json:"version"`
	BuildVersion         string `json:"buildVersion,omitempty"`
	Date                 string `json:"date"`
	LocalizedDescription string `json:"localizedDescription,omitempty"`
	DownloadURL          string `json:"downloadURL"`
	Size                 int64  `json:"size"`
	SHA256               string `json:"sha256,omitempty"`
	MinOSVersion         string `json:"minOSVersion,omitempty"`
}

type sideStoreApp struct {
	Name                 string             `json:"name"`
	BundleIdentifier     string             `json:"bundleIdentifier"`
	DeveloperName        string             `json:"developerName"`
	Subtitle             string             `json:"subtitle,omitempty"`
	LocalizedDescription string             `json:"localizedDescription"`
	IconURL              string             `json:"iconURL"`
	TintColor            string             `json:"tintColor,omitempty"`
	Version              string             `json:"version"`
	VersionDate          string             `json:"versionDate"`
	VersionDescription   string             `json:"versionDescription,omitempty"`
	DownloadURL          string             `json:"downloadURL"`
	Size                 int64              `json:"size"`
	Versions             []sideStoreVersion `json:"versions"`
}

type sideStoreSource struct {
	Name        string         `json:"name"`
	Identifier  string         `json:"identifier"`
	SourceURL   string         `json:"sourceURL"`
	Subtitle    string         `json:"subtitle,omitempty"`
	Description string         `json:"description,omitempty"`
	IconURL     string         `json:"iconURL,omitempty"`
	TintColor   string         `json:"tintColor,omitempty"`
	Apps        []sideStoreApp `json:"apps"`
	News        []any          `json:"news"`
}

func (s *service) releasesPath() string {
	if s.releasesDir != "" {
		return s.releasesDir
	}
	return "data/releases"
}

func (s *service) releasePublicOrigin() string {
	if s.publicOrigin != "" {
		return strings.TrimRight(s.publicOrigin, "/")
	}
	return origin
}

func (s *service) validAppDistToken(token string) bool {
	return len(s.appDistToken) >= 16 && matches(token, s.appDistToken)
}

func safeReleaseFilename(name string) bool {
	if name == "" || name != filepath.Base(name) || strings.Contains(name, "..") || strings.ContainsAny(name, `/\`) {
		return false
	}
	if name == "source.json" || name == "icon.png" {
		return true
	}
	return validIPAFileRe.MatchString(name)
}

func (s *service) loadReleaseManifest() (*releaseManifest, error) {
	raw, err := os.ReadFile(filepath.Join(s.releasesPath(), "manifest.json"))
	if err != nil {
		return nil, err
	}
	var m releaseManifest
	if err := json.Unmarshal(raw, &m); err != nil {
		return nil, err
	}
	if strings.TrimSpace(m.Name) == "" {
		m.Name = "Yori Private Releases"
	}
	if strings.TrimSpace(m.Identifier) == "" {
		m.Identifier = "xyz.f50.personal.inbox.source"
	}
	if strings.TrimSpace(m.DeveloperName) == "" {
		m.DeveloperName = "Yori Self-Hosted"
	}
	if strings.TrimSpace(m.AppName) == "" {
		m.AppName = "Yori"
	}
	if strings.TrimSpace(m.BundleIdentifier) == "" {
		m.BundleIdentifier = "xyz.f50.personal.inbox"
	}
	if strings.TrimSpace(m.AppDescription) == "" {
		m.AppDescription = "Yori iOS 客户端"
	}
	if strings.TrimSpace(m.TintColor) == "" {
		m.TintColor = "#1d8a56"
	}
	valid := make([]releaseVersion, 0, len(m.Versions))
	for _, v := range m.Versions {
		if strings.TrimSpace(v.Version) == "" || strings.TrimSpace(v.Date) == "" || !safeReleaseFilename(v.File) || !strings.HasSuffix(v.File, ".ipa") || v.Size <= 0 {
			continue
		}
		info, statErr := os.Lstat(filepath.Join(s.releasesPath(), v.File))
		if statErr != nil || !info.Mode().IsRegular() || info.Size() != v.Size {
			continue
		}
		v.SHA256 = strings.ToLower(strings.TrimSpace(v.SHA256))
		valid = append(valid, v)
	}
	m.Versions = valid
	return &m, nil
}

func (s *service) buildSideStoreSource(m *releaseManifest, token string) sideStoreSource {
	base := s.releasePublicOrigin() + "/app/" + url.PathEscape(token)
	sourceURL := base + "/source.json"
	iconURL := base + "/icon.png"

	versions := make([]sideStoreVersion, 0, len(m.Versions))
	for _, v := range m.Versions {
		versions = append(versions, sideStoreVersion{
			Version:              v.Version,
			BuildVersion:         v.BuildVersion,
			Date:                 v.Date,
			LocalizedDescription: v.LocalizedDescription,
			DownloadURL:          base + "/" + url.PathEscape(v.File),
			Size:                 v.Size,
			SHA256:               v.SHA256,
			MinOSVersion:         v.MinOSVersion,
		})
	}

	apps := make([]sideStoreApp, 0, 1)
	if len(versions) > 0 {
		latest := versions[0]
		apps = append(apps, sideStoreApp{
			Name:                 m.AppName,
			BundleIdentifier:     m.BundleIdentifier,
			DeveloperName:        m.DeveloperName,
			Subtitle:             m.AppSubtitle,
			LocalizedDescription: m.AppDescription,
			IconURL:              iconURL,
			TintColor:            m.TintColor,
			Version:              latest.Version,
			VersionDate:          latest.Date,
			VersionDescription:   latest.LocalizedDescription,
			DownloadURL:          latest.DownloadURL,
			Size:                 latest.Size,
			Versions:             versions,
		})
	}

	return sideStoreSource{
		Name:        m.Name,
		Identifier:  m.Identifier,
		SourceURL:   sourceURL,
		Subtitle:    m.Subtitle,
		Description: m.Description,
		IconURL:     iconURL,
		TintColor:   m.TintColor,
		Apps:        apps,
		News:        []any{},
	}
}

func (s *service) handleAppDist(w http.ResponseWriter, r *http.Request) {
	token := r.PathValue("token")
	if !s.validAppDistToken(token) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	file := r.PathValue("file")
	if !safeReleaseFilename(file) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if file == "source.json" {
		m, err := s.loadReleaseManifest()
		if err != nil || len(m.Versions) == 0 {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		payload := s.buildSideStoreSource(m, token)
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(payload)
		return
	}

	fullPath := filepath.Join(s.releasesPath(), file)
	info, err := os.Lstat(fullPath)
	if err != nil || !info.Mode().IsRegular() {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if strings.HasSuffix(file, ".ipa") {
		_ = http.NewResponseController(w).SetWriteDeadline(time.Time{})
		w.Header().Set("Content-Type", "application/octet-stream")
		w.Header().Set("Content-Disposition", `attachment; filename="`+file+`"`)
	} else if file == "icon.png" {
		w.Header().Set("Content-Type", "image/png")
	}
	http.ServeFile(w, r, fullPath)
}

func (s *service) handleAppRelease(w http.ResponseWriter, r *http.Request) {
	if !s.isAdmin(r) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")

	if len(s.appDistToken) < 16 {
		_ = json.NewEncoder(w).Encode(map[string]any{"available": false})
		return
	}
	m, err := s.loadReleaseManifest()
	if err != nil || len(m.Versions) == 0 {
		_ = json.NewEncoder(w).Encode(map[string]any{"available": false})
		return
	}
	latest := m.Versions[0]
	base := s.releasePublicOrigin() + "/app/" + url.PathEscape(s.appDistToken)
	sourceURL := base + "/source.json"
	downloadURL := base + "/" + url.PathEscape(latest.File)

	_ = json.NewEncoder(w).Encode(map[string]any{
		"available":             true,
		"version":               latest.Version,
		"build_version":         latest.BuildVersion,
		"date":                  latest.Date,
		"notes":                 latest.LocalizedDescription,
		"size":                  latest.Size,
		"sha256":                latest.SHA256,
		"source_url":            sourceURL,
		"download_url":          downloadURL,
		"sidestore_install_url": "sidestore://install?url=" + url.QueryEscape(downloadURL),
		"sidestore_source_url":  "sidestore://source?url=" + url.QueryEscape(sourceURL),
	})
}
