package handoff

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
)

func appCookies(r *http.Request) map[string]string {
	cookies := make(map[string]string)
	for _, name := range cookieNames {
		if c, err := r.Cookie(name); err == nil && c.Value != "" && len(c.Value) <= 4096 {
			cookies[name] = c.Value
		}
	}
	return cookies
}

func (h *Handler) validSession(r *http.Request, cookies map[string]string) bool {
	if cookies[cookieNames[0]] == "" {
		return false
	}
	req, _ := http.NewRequestWithContext(r.Context(), "GET", h.origin.JoinPath("health").String(), nil)
	req.Header.Set("User-Agent", "Mozilla/5.0")
	req.Header.Set("Accept", "application/json")
	for name, value := range cookies {
		req.AddCookie(&http.Cookie{Name: name, Value: value})
	}
	response, err := h.client.Do(req)
	if err != nil {
		return false
	}
	defer response.Body.Close()
	var health struct {
		OK bool `json:"ok"`
	}
	return response.StatusCode == http.StatusOK && json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&health) == nil && health.OK
}

func (h *Handler) redirectToTeleport(w http.ResponseWriter, r *http.Request) {
	req, _ := http.NewRequestWithContext(r.Context(), "GET", h.origin.JoinPath("health").String(), nil)
	req.Header.Set("User-Agent", "Mozilla/5.0")
	response, err := h.client.Do(req)
	if err != nil {
		http.Error(w, "Cannot reach Teleport", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	location, err := response.Location()
	if err != nil || response.StatusCode < 300 || response.StatusCode >= 400 || location.Scheme != "https" || location.User != nil || !strings.HasPrefix(location.Path, "/web/launch/") {
		http.Error(w, "Teleport application login is unavailable", http.StatusBadGateway)
		return
	}
	query := location.Query()
	query.Set("path", authorizePath+"?"+r.URL.Query().Encode())
	location.RawQuery = query.Encode()
	http.Redirect(w, r, location.String(), http.StatusSeeOther)
}
