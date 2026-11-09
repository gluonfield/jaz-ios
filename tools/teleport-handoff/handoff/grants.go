package handoff

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"sync"
	"time"
)

type grant struct {
	challenge string
	cookies   map[string]string
	expires   time.Time
}

type grants struct {
	sync.Mutex
	items map[string]grant
}

func randomToken() string {
	var bytes [32]byte
	rand.Read(bytes[:])
	return base64.RawURLEncoding.EncodeToString(bytes[:])
}

func validToken(value string) bool {
	b, err := base64.RawURLEncoding.DecodeString(value)
	return err == nil && len(b) == 32 && base64.RawURLEncoding.EncodeToString(b) == value
}

func (s *grants) issue(challenge string, cookies map[string]string) (string, bool) {
	s.Lock()
	defer s.Unlock()
	now := time.Now()
	for code, g := range s.items {
		if !g.expires.After(now) {
			delete(s.items, code)
		}
	}
	if len(s.items) >= 1024 {
		return "", false
	}
	code := randomToken()
	s.items[code] = grant{challenge: challenge, cookies: cookies, expires: now.Add(time.Minute)}
	return code, true
}

func (s *grants) redeem(code, verifier string) (map[string]string, bool) {
	if !validToken(code) || !validToken(verifier) {
		return nil, false
	}
	digest := sha256.Sum256([]byte(verifier))
	challenge := base64.RawURLEncoding.EncodeToString(digest[:])
	s.Lock()
	defer s.Unlock()
	g, ok := s.items[code]
	if !ok || !g.expires.After(time.Now()) || subtle.ConstantTimeCompare([]byte(challenge), []byte(g.challenge)) != 1 {
		return nil, false
	}
	delete(s.items, code)
	return g.cookies, true
}
