package main

import (
	"context"
	"encoding/base64"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/types"
)

func profileURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") {
		return false
	}
	host := strings.ToLower(u.Hostname())
	for _, suffix := range []string{"whatsapp.net", "whatsapp.com", "fbcdn.net"} {
		if host == suffix || strings.HasSuffix(host, "."+suffix) {
			return true
		}
	}
	return false
}
func downloadProfile(ctx context.Context, raw string) ([]byte, error) {
	if !profileURL(raw) {
		return nil, errors.New("photo")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, raw, nil)
	if err != nil {
		return nil, err
	}
	client := http.Client{Timeout: 15 * time.Second, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) > 3 || !profileURL(r.URL.String()) {
			return errors.New("photo")
		}
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, errors.New("photo")
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, 2*1024*1024+1))
	if err != nil || len(data) > 2*1024*1024 {
		return nil, errors.New("photo")
	}
	if _, _, _, ok := validImage(data); !ok {
		return nil, errors.New("photo")
	}
	return data, nil
}
func (b *bridge) profile(id string) (object, string) {
	jid, err := parseChat(id)
	if err != nil {
		return nil, "target"
	}
	var exists int
	if b.db.QueryRow(`SELECT 1 FROM synapse_chats WHERE id=?`, id).Scan(&exists) != nil {
		return nil, "target"
	}
	var cached []byte
	var checked int64
	_ = b.db.QueryRow(`SELECT data,checked FROM synapse_profiles WHERE chat=?`, id).Scan(&cached, &checked)
	if time.Now().Unix()-checked < 86400 {
		return object{"data": base64.StdEncoding.EncodeToString(cached)}, ""
	}
	if !b.client.IsConnected() {
		return nil, "connection"
	}
	ctx, cancel := context.WithTimeout(b.ctx, 30*time.Second)
	defer cancel()
	// This also stores verified business names in whatsmeow's encrypted contacts.
	if jid.Server != types.GroupServer && jid != types.PSAJID {
		if _, err = b.client.GetUserInfo(ctx, []types.JID{jid}); err == nil {
			_ = b.refreshName(jid)
			b.changed()
		}
	} else if jid == types.PSAJID {
		_ = b.saveChat(id, "WhatsApp")
		b.changed()
	}
	info, err := b.client.GetProfilePictureInfo(ctx, jid, &whatsmeow.GetProfilePictureParams{Preview: true})
	if err == nil && info != nil {
		cached, err = downloadProfile(ctx, info.URL)
	}
	// No/hidden picture is normal. Retry failures after five minutes; successful
	// profiles after a day. Never persist the signed CDN URL outside the cipher DB.
	stamp := time.Now().Unix()
	if err != nil {
		cached = nil
		stamp -= 86400 - 300
	}
	if _, e := b.db.Exec(`INSERT INTO synapse_profiles(chat,data,checked) VALUES(?,?,?) ON CONFLICT(chat) DO UPDATE SET data=excluded.data,checked=excluded.checked`, id, cached, stamp); e != nil {
		return nil, "storage"
	}
	return object{"data": base64.StdEncoding.EncodeToString(cached)}, ""
}
