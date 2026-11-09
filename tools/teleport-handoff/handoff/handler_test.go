package handoff

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func fixture(t *testing.T) (*Handler, url.Values, string) {
	t.Helper()
	upstream := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/health" || r.Header.Get("Authorization") != "" {
			t.Errorf("unexpected upstream request: %s", r.URL.Path)
		}
		for _, cookie := range r.Cookies() {
			if cookie.Name != cookieNames[0] && cookie.Name != cookieNames[1] {
				t.Error("forwarded non-application cookie")
			}
		}
		cookie, err := r.Cookie(cookieNames[0])
		if err != nil || cookie.Value != "valid-session" {
			http.Redirect(w, r, "https://proxy.example.com/web/launch/app.example.com?path=%2Fhealth", http.StatusFound)
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	t.Cleanup(upstream.Close)
	h, err := New(upstream.URL)
	if err != nil {
		t.Fatal(err)
	}
	h.client.Transport = upstream.Client().Transport
	verifier := randomToken()
	digest := sha256.Sum256([]byte(verifier))
	values := url.Values{"state": {randomToken()}, "code_challenge": {base64.RawURLEncoding.EncodeToString(digest[:])}}
	return h, values, verifier
}

func serve(h *Handler, method, path, body string, cookies ...*http.Cookie) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, h.origin.String()+path, strings.NewReader(body))
	if method == "POST" {
		r.Header.Set("Origin", h.origin.String())
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	for _, c := range cookies {
		r.AddCookie(c)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func approve(t *testing.T, h *Handler, values url.Values) (string, *http.Cookie) {
	t.Helper()
	appCookie := &http.Cookie{Name: cookieNames[0], Value: "valid-session"}
	w := serve(h, "GET", authorizePath+"?"+values.Encode(), "", appCookie)
	if w.Code != 200 || !strings.Contains(w.Body.String(), "Connect Jaz") {
		t.Fatalf("approval page: %d %s", w.Code, w.Body.String())
	}
	csrf := w.Result().Cookies()[0]
	if !csrf.Secure || !csrf.HttpOnly || csrf.Path != "/" {
		t.Fatal("insecure CSRF cookie")
	}
	values.Set("csrf", csrf.Value)
	w = serve(h, "POST", authorizePath, values.Encode(), appCookie, csrf)
	if w.Code != http.StatusSeeOther {
		t.Fatalf("approve: %d %s", w.Code, w.Body.String())
	}
	callback, err := url.Parse(w.Header().Get("Location"))
	if err != nil || callback.Scheme != "jaz" || callback.Host != "teleport" || callback.Path != "/callback" || callback.Query().Get("state") != values.Get("state") {
		t.Fatal("invalid callback")
	}
	if strings.Contains(callback.String(), "valid-session") {
		t.Fatal("session leaked in URL")
	}
	return callback.Query().Get("code"), csrf
}

func TestBrowserApprovalAndPKCERedemption(t *testing.T) {
	h, values, verifier := fixture(t)
	code, _ := approve(t, h, values)
	for _, test := range []struct {
		verifier string
		status   int
	}{{randomToken(), 400}, {verifier, 200}, {verifier, 400}} {
		body, _ := json.Marshal(map[string]string{"code": code, "code_verifier": test.verifier})
		w := serve(h, "POST", tokenPath, string(body))
		if w.Code != test.status || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("token: %d %s", w.Code, w.Body.String())
		}
		if w.Code == 200 {
			var cookies map[string]string
			if json.Unmarshal(w.Body.Bytes(), &cookies) != nil || len(cookies) != 1 || cookies[cookieNames[0]] != "valid-session" {
				t.Fatal("unexpected session response")
			}
		}
	}
}

func TestLoginRedirectPreservesReturnPathWithoutForwardingCredentials(t *testing.T) {
	h, values, _ := fixture(t)
	w := serve(h, "GET", authorizePath+"?"+values.Encode(), "", &http.Cookie{Name: "unrelated", Value: "secret"})
	location, err := url.Parse(w.Header().Get("Location"))
	if err != nil || w.Code != 303 || location.Host != "proxy.example.com" || location.Query().Get("path") != authorizePath+"?"+values.Encode() {
		t.Fatalf("unexpected redirect: %d %s", w.Code, location)
	}
}

func TestApprovalRejectsCSRFAndExpiredSession(t *testing.T) {
	h, values, _ := fixture(t)
	csrf := randomToken()
	values.Set("csrf", csrf)
	for _, test := range []struct {
		origin, formCSRF, cookieValue string
		status                        int
	}{
		{"https://attacker.example", csrf, "valid-session", 403},
		{"", csrf, "valid-session", 403},
		{h.origin.String(), randomToken(), "valid-session", 403},
		{h.origin.String(), csrf, "expired-session", 401},
	} {
		values.Set("csrf", test.formCSRF)
		r := httptest.NewRequest("POST", h.origin.String()+authorizePath, strings.NewReader(values.Encode()))
		r.Header.Set("Origin", test.origin)
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		r.AddCookie(&http.Cookie{Name: csrfCookie, Value: csrf})
		r.AddCookie(&http.Cookie{Name: cookieNames[0], Value: test.cookieValue})
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != test.status || len(h.grants.items) != 0 {
			t.Fatalf("CSRF/session accepted: %d", w.Code)
		}
	}
}

func TestGrantExpiryCapacityAndAtomicConsumption(t *testing.T) {
	h, values, verifier := fixture(t)
	code, _ := h.grants.issue(values.Get("code_challenge"), map[string]string{cookieNames[0]: "synthetic"})
	var successes atomic.Int32
	var wg sync.WaitGroup
	for range 20 {
		wg.Go(func() {
			if _, ok := h.grants.redeem(code, verifier); ok {
				successes.Add(1)
			}
		})
	}
	wg.Wait()
	if successes.Load() != 1 {
		t.Fatal("grant was not consumed atomically")
	}
	h.grants.items[code] = grant{challenge: values.Get("code_challenge"), expires: time.Now().Add(-time.Second)}
	if _, ok := h.grants.redeem(code, verifier); ok {
		t.Fatal("expired grant redeemed")
	}
	for range 1024 {
		if _, ok := h.grants.issue(values.Get("code_challenge"), nil); !ok {
			t.Fatal("expired grant was not pruned")
		}
	}
	if _, ok := h.grants.issue(values.Get("code_challenge"), nil); ok {
		t.Fatal("unbounded grants")
	}
}

func TestDiscoveryValidationAndHostIsolation(t *testing.T) {
	for _, origin := range []string{"http://app.example", "https://user@app.example", "https://app.example/path", "https://app.example?foo=bar", "https://app.example#fragment"} {
		if _, err := New(origin); err == nil {
			t.Errorf("accepted %s", origin)
		}
	}
	canonical, err := New("https://APP.EXAMPLE:443/")
	if err != nil || canonical.origin.String() != "https://app.example" || !canonical.sameOrigin("https://APP.EXAMPLE:443") || canonical.sameOrigin("http://app.example") || canonical.sameOrigin("https://app.example:8443") {
		t.Fatal("origin normalization failed")
	}
	h, values, _ := fixture(t)
	w := serve(h, "GET", discoveryPath, "")
	if w.Code != 200 || w.Body.String() != "{\"version\":1}\n" {
		t.Fatal("discovery failed")
	}
	r := httptest.NewRequest("GET", "https://attacker.example"+discoveryPath, nil)
	w = httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 400 {
		t.Fatal("untrusted host accepted")
	}
	values.Add("state", randomToken())
	w = serve(h, "GET", authorizePath+"?"+values.Encode(), "")
	if w.Code != 400 {
		t.Fatal("ambiguous state accepted")
	}
	w = serve(h, "POST", tokenPath, strings.Repeat("x", 5000))
	if w.Code != 400 {
		t.Fatal("oversized token request accepted")
	}
}

func TestRedirectsCannotReceiveApplicationCookies(t *testing.T) {
	var leaked atomic.Bool
	sink := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { leaked.Store(true) }))
	defer sink.Close()
	redirect := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, sink.URL, 307)
	}))
	defer redirect.Close()
	h, _ := New(redirect.URL)
	h.client.Transport = redirect.Client().Transport
	r := httptest.NewRequest("GET", redirect.URL, nil)
	if h.validSession(r, map[string]string{cookieNames[0]: "secret"}) || leaked.Load() {
		t.Fatal("session followed a redirect")
	}
	w := serve(h, "GET", authorizePath+"?state="+randomToken()+"&code_challenge="+randomToken(), "")
	if w.Code != 502 {
		t.Fatal("non-Teleport redirect accepted")
	}
}
