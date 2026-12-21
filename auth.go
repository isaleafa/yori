package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"net/http"
	"time"
)

func matches(a, b string) bool { return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }

func cookie(value string, age int) *http.Cookie {
	return &http.Cookie{
		Name:     "__Host-inbox",
		Path:     "/",
		Value:    value,
		Secure:   true,
		HttpOnly: true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   age,
	}
}

func (s *service) login(w http.ResponseWriter, r *http.Request) {
	var input struct{ Password string }
	if json.NewDecoder(r.Body).Decode(&input) != nil || !matches(input.Password, s.admin) {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	token := rand.Text()
	hash := sha256.Sum256([]byte(token))
	const lifetime = 7 * 86400
	if _, err := s.db.ExecContext(r.Context(), "DELETE FROM sessions WHERE expires <= unixepoch()"); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	if _, err := s.db.ExecContext(r.Context(), "INSERT INTO sessions VALUES(?,?)", hash[:], time.Now().Unix()+lifetime); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	http.SetCookie(w, cookie(token, lifetime))
	w.WriteHeader(http.StatusNoContent)
}

func session(r *http.Request) []byte {
	c, err := r.Cookie("__Host-inbox")
	if err != nil {
		return nil
	}
	hash := sha256.Sum256([]byte(c.Value))
	return hash[:]
}

func (s *service) logout(w http.ResponseWriter, r *http.Request) {
	if _, err := s.db.ExecContext(r.Context(), "DELETE FROM sessions WHERE token=? OR expires<=unixepoch()", session(r)); err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	http.SetCookie(w, cookie("", -1))
	w.WriteHeader(http.StatusNoContent)
}

func (s *service) validSession(r *http.Request) bool {
	var valid int
	return s.db.QueryRowContext(r.Context(), "SELECT 1 FROM sessions WHERE token=? AND expires>unixepoch()", session(r)).Scan(&valid) == nil
}
