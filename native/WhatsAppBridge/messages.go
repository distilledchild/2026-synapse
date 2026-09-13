package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"strings"
	"time"
)

func parseChat(s string) (types.JID, error) {
	if !supportedChat(s) {
		return types.JID{}, errors.New("target")
	}
	return types.ParseJID(s)
}
func (b *bridge) canonical(jid types.JID) types.JID {
	jid = jid.ToNonAD()
	if jid.Server == types.HiddenUserServer && b.client.Store.LIDs != nil {
		pn, err := b.client.Store.LIDs.GetPNForLID(b.ctx, jid)
		if err == nil && !pn.IsEmpty() {
			if b.mergeAlias(jid.String(), pn.ToNonAD().String()) != nil {
				b.fail()
			}
			return pn.ToNonAD()
		}
	}
	return jid
}
func (b *bridge) name(jid types.JID, fallback string) string {
	if jid.ToNonAD() == types.PSAJID {
		return "WhatsApp"
	}
	if jid.Server == types.GroupServer {
		return fallback
	}
	if b.client.Store.Contacts == nil {
		return fallback
	}
	contact, _ := b.client.Store.Contacts.GetContact(b.ctx, jid)
	for _, name := range []string{contact.FullName, contact.FirstName, contact.BusinessName, contact.PushName, fallback} {
		if name != "" {
			return name
		}
	}
	if jid.Server == types.HiddenUserServer && b.client.Store.LIDs != nil {
		pn, err := b.client.Store.LIDs.GetPNForLID(b.ctx, jid)
		if err == nil && !pn.IsEmpty() {
			return b.name(pn, fallback)
		}
	}
	return ""
}
func (b *bridge) refreshName(jid types.JID) error {
	title := b.name(jid, "")
	if title == "" {
		return nil
	}
	jid = b.canonical(jid)
	_, err := b.db.Exec(`UPDATE synapse_chats SET title=? WHERE id=?`, title, jid.ToNonAD().String())
	return err
}
func normalize(e *events.Message) (message, []byte, bool) {
	m := message{ID: e.Info.ID, Chat: e.Info.Chat.ToNonAD().String(), Sender: e.Info.Sender.ToNonAD().String(), SenderName: e.Info.PushName, Date: e.Info.Timestamp.Unix(), Outgoing: e.Info.IsFromMe, Status: "sent", Kind: "text"}
	p := e.Message
	if p == nil || !supportedChat(m.Chat) || m.ID == "" {
		return m, nil, false
	}
	if e.IsViewOnce || e.IsEphemeral || p.GetViewOnceMessage() != nil || p.GetEphemeralMessage() != nil {
		m.Text = "Disappearing message · Open WhatsApp"
		m.Kind = "notice"
		return m, nil, true
	}
	if p.GetProtocolMessage() != nil || p.GetSenderKeyDistributionMessage() != nil || p.GetReactionMessage() != nil {
		return m, nil, false
	}
	c := content(p)
	if c.photo.GetViewOnce() || c.video.GetViewOnce() {
		m.Text = "Disappearing message · Open WhatsApp"
		m.Kind = "notice"
		return m, nil, true
	}
	m.Text = c.text
	if c.kind != "" {
		m.Kind = c.kind
	}
	m.HasPreview = c.photo != nil || len(c.thumbnail) > 0
	if m.Text == "" && m.Kind == "text" {
		if proto.Size(p) == 0 {
			return m, nil, false
		}
		m.Text = "Unsupported message · Open WhatsApp"
		m.Kind = "unsupported"
	}
	raw, _ := proto.Marshal(p)
	return m, raw, true
}
func (b *bridge) receiveMessage(e *events.Message) {
	copyEvent := *e
	e = &copyEvent
	e.Info.Chat = b.canonical(e.Info.Chat)
	id := e.Info.Chat.String()
	if !supportedChat(id) {
		return
	}
	if p := e.Message.GetProtocolMessage(); p != nil {
		switch p.GetType() {
		case waE2E.ProtocolMessage_REVOKE:
			if b.removeMessage(id, p.GetKey().GetID()) != nil {
				b.fail()
			}
		case waE2E.ProtocolMessage_MESSAGE_EDIT:
			edit := *e
			edit.Message = p.GetEditedMessage()
			updated, _, ok := normalize(&edit)
			if ok {
				data, _ := json.Marshal(object{"text": updated.Text, "kind": updated.Kind})
				if _, err := b.db.Exec(`INSERT INTO synapse_changes(chat,id,payload) VALUES(?,?,?) ON CONFLICT(chat,id) DO UPDATE SET payload=CASE WHEN payload IS NULL THEN NULL ELSE excluded.payload END`, id, p.GetKey().GetID(), data); err != nil {
					b.fail()
					return
				}
				var old, raw []byte
				if b.db.QueryRow(`SELECT payload,raw FROM synapse_messages WHERE chat=? AND id=?`, id, p.GetKey().GetID()).Scan(&old, &raw) == nil {
					var m message
					if json.Unmarshal(old, &m) == nil {
						if b.saveMessage(m, raw, true) != nil {
							b.fail()
						}
					}
				}
			}
		}
		return
	}
	m, raw, ok := normalize(e)
	if !ok {
		return
	}
	fallback := ""
	if !e.Info.IsFromMe && !e.Info.IsGroup {
		fallback = e.Info.PushName
		if e.Info.VerifiedName != nil {
			fallback = e.Info.VerifiedName.Details.GetVerifiedName()
		}
	}
	if b.saveChat(id, b.name(e.Info.Chat, fallback)) != nil {
		b.fail()
		return
	}
	if m.SenderName == "" {
		m.SenderName = b.name(e.Info.Sender, "")
	}
	if b.saveMessage(m, raw, false) != nil {
		b.fail()
	}
}
func (b *bridge) receipt(e *events.Receipt) {
	b.dataMutex.Lock()
	defer b.dataMutex.Unlock()
	status := "delivered"
	switch e.Type {
	case types.ReceiptTypeRead, types.ReceiptTypeReadSelf:
		status = "read"
	case types.ReceiptTypeDelivered:
	default:
		return
	}
	for _, id := range e.MessageIDs {
		var raw []byte
		chat := b.canonical(e.Chat).String()
		if b.db.QueryRow(`SELECT payload FROM synapse_messages WHERE chat=? AND id=?`, chat, id).Scan(&raw) != nil {
			continue
		}
		var m message
		if json.Unmarshal(raw, &m) != nil || !m.Outgoing {
			continue
		}
		if m.Status == "read" {
			continue
		}
		m.Status = status
		data, _ := json.Marshal(m)
		if _, err := b.db.Exec(`UPDATE synapse_messages SET payload=? WHERE chat=? AND id=?`, data, chat, id); err != nil {
			b.fail()
		}
		_, _ = b.db.Exec(`UPDATE synapse_outbox SET status=? WHERE chat=? AND id=?`, status, chat, id)
	}
}
func validImage(data []byte) (string, int, int, bool) {
	if len(data) == 0 || len(data) > 20*1024*1024 {
		return "", 0, 0, false
	}
	config, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || (format != "jpeg" && format != "png") || config.Width <= 0 || config.Height <= 0 || int64(config.Width)*int64(config.Height) > 80_000_000 {
		return "", 0, 0, false
	}
	return "image/" + format, config.Width, config.Height, true
}
func (b *bridge) send(r request) (object, string) {
	if len(r.Text) > 64*1024 {
		return nil, "invalid"
	}
	if !b.client.IsLoggedIn() || !b.client.IsConnected() {
		return nil, "closed"
	}
	jid, err := parseChat(r.Chat)
	if err != nil || strings.TrimSpace(r.Token) == "" || len(r.Token) > 100 {
		return nil, "invalid"
	}
	var exists int
	if b.db.QueryRow(`SELECT count(*) FROM synapse_chats WHERE id=?`, r.Chat).Scan(&exists) != nil || exists != 1 {
		return nil, "target"
	}
	var oldID, oldStatus string
	err = b.db.QueryRow(`SELECT id,status FROM synapse_outbox WHERE token=?`, r.Token).Scan(&oldID, &oldStatus)
	if err == nil {
		return object{"messageID": oldID, "status": oldStatus}, ""
	}
	if err != sql.ErrNoRows {
		return nil, "storage"
	}
	p := &waE2E.Message{Conversation: proto.String(r.Text)}
	var data []byte
	if r.Photo != "" {
		data, err = base64.StdEncoding.DecodeString(r.Photo)
		if err != nil {
			return nil, "photo"
		}
		if _, _, _, ok := validImage(data); !ok {
			return nil, "photo"
		}
	} else if strings.TrimSpace(r.Text) == "" || len(r.Text) > 64*1024 {
		return nil, "invalid"
	}
	id := b.client.GenerateMessageID()
	if _, err = b.db.Exec(`INSERT INTO synapse_outbox(token,chat,id,status) VALUES(?,?,?,'preparing')`, r.Token, r.Chat, id); err != nil {
		return nil, "storage"
	}
	ctx, cancel := context.WithTimeout(b.ctx, 90*time.Second)
	defer cancel()
	if len(data) > 0 {
		media, uploadErr := b.client.Upload(ctx, data, whatsmeow.MediaImage)
		if uploadErr != nil {
			_, _ = b.db.Exec(`UPDATE synapse_outbox SET status='failed' WHERE token=?`, r.Token)
			return nil, "photo"
		}
		mime, w, h, _ := validImage(data)
		p = &waE2E.Message{ImageMessage: &waE2E.ImageMessage{URL: proto.String(media.URL), DirectPath: proto.String(media.DirectPath), MediaKey: media.MediaKey, FileEncSHA256: media.FileEncSHA256, FileSHA256: media.FileSHA256, FileLength: proto.Uint64(uint64(len(data))), Mimetype: proto.String(mime), Width: proto.Uint32(uint32(w)), Height: proto.Uint32(uint32(h)), Caption: proto.String(r.Text)}}
	}
	if _, err = b.db.Exec(`UPDATE synapse_outbox SET status='unknown' WHERE token=?`, r.Token); err != nil {
		return nil, "storage"
	}
	event := &events.Message{Info: types.MessageInfo{ID: id, Timestamp: time.Now(), MessageSource: types.MessageSource{Chat: jid, IsFromMe: true}}, Message: p}
	m, raw, _ := normalize(event)
	m.Status = "unknown"
	if err = b.saveMessage(m, raw, false); err != nil {
		return nil, "storage"
	}
	b.changed()
	response, err := b.client.SendMessage(ctx, jid, p, whatsmeow.SendRequestExtra{ID: id})
	if err != nil {
		return object{"messageID": id, "status": "unknown"}, ""
	}
	m.Status = "sent"
	m.Date = response.Timestamp.Unix()
	var current []byte
	if b.db.QueryRow(`SELECT payload FROM synapse_messages WHERE chat=? AND id=?`, r.Chat, id).Scan(&current) == nil {
		var stored message
		if json.Unmarshal(current, &stored) == nil && (stored.Status == "read" || stored.Status == "delivered") {
			m.Status = stored.Status
		}
	}
	if b.saveMessage(m, raw, true) != nil {
		return object{"messageID": id, "status": "unknown"}, ""
	}
	if len(data) > 0 {
		_, _ = b.db.Exec(`UPDATE synapse_messages SET media=? WHERE chat=? AND id=?`, data, r.Chat, id)
	}
	_, _ = b.db.Exec(`UPDATE synapse_outbox SET status=? WHERE token=?`, m.Status, r.Token)
	b.changed()
	return object{"messageID": id, "status": m.Status}, ""
}
func (b *bridge) photo(chat, id string) ([]byte, error) {
	var raw, cached []byte
	if err := b.db.QueryRow(`SELECT raw,media FROM synapse_messages WHERE chat=? AND id=?`, chat, id).Scan(&raw, &cached); err != nil {
		return nil, err
	}
	if len(cached) > 0 {
		return cached, nil
	}
	p := &waE2E.Message{}
	if proto.Unmarshal(raw, p) != nil {
		return nil, errors.New("photo")
	}
	c := content(p)
	if c.photo.GetViewOnce() || c.video.GetViewOnce() {
		return nil, errors.New("photo")
	}
	data := c.thumbnail
	var err error
	if c.photo != nil {
		if c.photo.GetFileLength() == 0 || c.photo.GetFileLength() > 20*1024*1024 {
			return nil, errors.New("size")
		}
		ctx, cancel := context.WithTimeout(b.ctx, 45*time.Second)
		defer cancel()
		data, err = b.client.Download(ctx, c.photo)
		if err != nil {
			// Keep a usable embedded preview when old full-resolution media has expired.
			data = c.photo.GetJPEGThumbnail()
			if _, _, _, ok := validImage(data); !ok {
				return nil, err
			}
		}
	}

	if _, _, _, ok := validImage(data); !ok {
		return nil, errors.New("photo")
	}
	if _, err = b.db.Exec(`UPDATE synapse_messages SET media=? WHERE chat=? AND id=?`, data, chat, id); err != nil {
		return nil, err
	}
	return data, nil
}
