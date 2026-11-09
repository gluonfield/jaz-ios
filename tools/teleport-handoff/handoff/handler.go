package handoff

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const discoveryPath = "/.well-known/jaz-teleport-auth"
const authorizePath = "/_jaz/teleport/authorize"
const tokenPath = "/_jaz/teleport/token"
const csrfCookie = "__Host-jaz_teleport_handoff"

var cookieNames = []string{"__Host-grv_app_session", "__Host-grv_app_session_subject"}

type Handler struct {
	origin *url.URL
	client *http.Client
	grants grants
	mux    *http.ServeMux
}

func New(origin string) (*Handler, error) {
	u, err := url.Parse(strings.TrimSpace(origin))
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return nil, errors.New("app-origin must be an HTTPS origin without credentials, a path, query or fragment")
	}
	u.Path = ""
	u.Host = strings.TrimSuffix(strings.ToLower(u.Host), ":443")
	h := &Handler{origin: u, client: &http.Client{Timeout: 10 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
		grants: grants{items: make(map[string]grant)}, mux: http.NewServeMux()}
	h.mux.HandleFunc("GET "+discoveryPath, func(w http.ResponseWriter, r *http.Request) { writeJSON(w, map[string]int{"version": 1}) })
	h.mux.HandleFunc("GET "+authorizePath, h.authorize)
	h.mux.HandleFunc("POST "+authorizePath, h.approve)
	h.mux.HandleFunc("POST "+tokenPath, h.token)
	return h, nil
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'")
	if strings.TrimSuffix(strings.ToLower(r.Host), ":443") != h.origin.Host {
		http.Error(w, "Unexpected host", http.StatusBadRequest)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 4096)
	h.mux.ServeHTTP(w, r)
}

func authorizationValues(values url.Values) (string, string, bool) {
	state, challenge := values.Get("state"), values.Get("code_challenge")
	return state, challenge, len(values["state"]) == 1 && len(values["code_challenge"]) == 1 && validToken(state) && validToken(challenge)
}

func (h *Handler) authorize(w http.ResponseWriter, r *http.Request) {
	state, challenge, ok := authorizationValues(r.URL.Query())
	if !ok {
		http.Error(w, "Invalid authorization request", http.StatusBadRequest)
		return
	}
	cookies := appCookies(r)
	if !h.validSession(r, cookies) {
		h.redirectToTeleport(w, r)
		return
	}
	csrf := randomToken()
	http.SetCookie(w, &http.Cookie{Name: csrfCookie, Value: csrf, Path: "/", MaxAge: 300, Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode})
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	_ = approvalPage.Execute(w, struct{ Host, State, Challenge, CSRF string }{h.origin.Host, state, challenge, csrf})
}

func (h *Handler) approve(w http.ResponseWriter, r *http.Request) {
	if !h.sameOrigin(r.Header.Get("Origin")) || r.ParseForm() != nil {
		http.Error(w, "Invalid approval request", http.StatusForbidden)
		return
	}
	state, challenge, ok := authorizationValues(r.PostForm)
	csrf, err := r.Cookie(csrfCookie)
	if !ok || err != nil || !validToken(r.PostForm.Get("csrf")) || subtle.ConstantTimeCompare([]byte(csrf.Value), []byte(r.PostForm.Get("csrf"))) != 1 {
		http.Error(w, "Approval expired; start again from Jaz", http.StatusForbidden)
		return
	}
	cookies := appCookies(r)
	if !h.validSession(r, cookies) {
		http.Error(w, "Teleport session expired; start again from Jaz", http.StatusUnauthorized)
		return
	}
	code, ok := h.grants.issue(challenge, cookies)
	if !ok {
		http.Error(w, "Please try again shortly", http.StatusServiceUnavailable)
		return
	}
	http.SetCookie(w, &http.Cookie{Name: csrfCookie, Path: "/", MaxAge: -1, Secure: true, HttpOnly: true, SameSite: http.SameSiteLaxMode})
	callback := &url.URL{Scheme: "jaz", Host: "teleport", Path: "/callback", RawQuery: url.Values{"code": {code}, "state": {state}}.Encode()}
	http.Redirect(w, r, callback.String(), http.StatusSeeOther)
}

func (h *Handler) token(w http.ResponseWriter, r *http.Request) {
	if origin := r.Header.Get("Origin"); origin != "" && !h.sameOrigin(origin) {
		http.Error(w, "Invalid origin", http.StatusForbidden)
		return
	}
	var request struct {
		Code     string `json:"code"`
		Verifier string `json:"code_verifier"`
	}
	decoder := json.NewDecoder(r.Body)
	if decoder.Decode(&request) != nil || decoder.Decode(&struct{}{}) != io.EOF {
		http.Error(w, "Invalid token request", http.StatusBadRequest)
		return
	}
	cookies, ok := h.grants.redeem(request.Code, request.Verifier)
	if !ok {
		http.Error(w, "Invalid or expired authorization code", http.StatusBadRequest)
		return
	}
	writeJSON(w, cookies)
}

func writeJSON(w http.ResponseWriter, value any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(value)
}

func (h *Handler) sameOrigin(value string) bool {
	u, err := url.Parse(value)
	return err == nil && u.Scheme == "https" && u.User == nil && u.Path == "" && u.RawQuery == "" && u.Fragment == "" &&
		strings.TrimSuffix(strings.ToLower(u.Host), ":443") == h.origin.Host
}
