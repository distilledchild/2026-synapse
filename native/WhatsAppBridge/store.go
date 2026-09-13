package main

import (
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	_ "github.com/mutecomm/go-sqlcipher/v4"
)

type object map[string]any

type message struct {
	ID         string `json:"id"`
	Chat       string `json:"chat"`
	Sender     string `json:"sender"`
	SenderName string `json:"senderName"`
	Text       string `json:"text"`
	Date       int64  `json:"date"`
	Outgoing   bool   `json:"outgoing"`
	Kind       string `json:"kind"`
	Status     string `json:"status"`
	HasPreview bool   `json:"hasPreview,omitempty"`
}
type chat struct {
	ID      string `json:"id"`
	Title   string `json:"title"`
	Preview string `json:"preview"`
	Date    int64  `json:"date"`
	Group   bool   `json:"group"`
}

func openStore(root, key string) (*sql.DB, error) {
	b, err := hex.DecodeString(key)
	if err != nil || len(b) != 32 || !filepath.IsAbs(root) {
		return nil, errors.New("storage")
	}
	if err = os.MkdirAll(root, 0700); err != nil {
		return nil, err
	}
	if info, e := os.Lstat(root); e != nil || info.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("storage")
	}
	resolved, err := filepath.EvalSymlinks(root)
	if err != nil {
		return nil, errors.New("storage")
	}
	root = resolved
	if err = os.Chmod(root, 0700); err != nil {
		return nil, err
	}
	path := filepath.Join(root, "whatsapp.db")
	if st, e := os.Lstat(path); e == nil && st.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("storage")
	}
	dsn := (&url.URL{Scheme: "file", Path: path}).String() + "?_pragma_key=x'" + key + "'&_foreign_keys=on&_busy_timeout=5000&_secure_delete=on"
	db, err := sql.Open("sqlite3", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	fail := func(e error) (*sql.DB, error) { db.Close(); return nil, e }
	var cipher string
	if err = db.QueryRow("PRAGMA cipher_version").Scan(&cipher); err != nil || cipher == "" {
		return fail(errors.New("encryption"))
	}
	if _, err = db.Exec("PRAGMA temp_store=MEMORY"); err != nil {
		return fail(err)
	}
	if _, err = db.Exec(`CREATE TABLE IF NOT EXISTS synapse_chats (id TEXT PRIMARY KEY, title TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS synapse_messages (chat TEXT NOT NULL, id TEXT NOT NULL, date INTEGER NOT NULL, payload BLOB NOT NULL, raw BLOB, media BLOB, PRIMARY KEY(chat,id));
 CREATE INDEX IF NOT EXISTS synapse_message_date ON synapse_messages(chat,date,id);
 CREATE TABLE IF NOT EXISTS synapse_changes (chat TEXT NOT NULL,id TEXT NOT NULL,payload BLOB,PRIMARY KEY(chat,id));
 CREATE TABLE IF NOT EXISTS synapse_history (chat TEXT PRIMARY KEY,state TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS synapse_profiles (chat TEXT PRIMARY KEY, data BLOB, checked INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS synapse_outbox (token TEXT PRIMARY KEY,chat TEXT NOT NULL,id TEXT NOT NULL,status TEXT NOT NULL);`); err != nil {
		return fail(err)
	}
	if err = os.Chmod(path, 0600); err != nil {
		return fail(err)
	}
	return db, nil
}
func supportedChat(id string) bool {
	parts := strings.Split(id, "@")
	if len(parts) != 2 || parts[0] == "" || strings.ContainsAny(parts[0], " \n\r/:\\") {
		return false
	}
	return parts[1] == "s.whatsapp.net" || parts[1] == "lid" || parts[1] == "g.us"
}
func (b *bridge) saveChat(id, title string) error {
	if !supportedChat(id) {
		return nil
	}
	_, err := b.db.Exec(`INSERT INTO synapse_chats(id,title) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET title=CASE WHEN excluded.title='' THEN title ELSE excluded.title END`, id, title)
	return err
}
func (b *bridge) saveMessage(m message, raw []byte, replace bool) error {
	b.dataMutex.Lock()
	defer b.dataMutex.Unlock()
	if !supportedChat(m.Chat) || m.ID == "" {
		return nil
	}
	var changed []byte
	err := b.db.QueryRow("SELECT payload FROM synapse_changes WHERE chat=? AND id=?", m.Chat, m.ID).Scan(&changed)
	if err == nil {
		if changed == nil {
			return nil
		}
		var edit struct {
			Text string `json:"text"`
			Kind string `json:"kind"`
		}
		if json.Unmarshal(changed, &edit) != nil {
			return errors.New("storage")
		}
		m.Text = edit.Text
		m.Kind = edit.Kind
		if m.Kind == "text" || m.Kind == "notice" {
			m.HasPreview = false
		}
	} else if err != sql.ErrNoRows {
		return err
	}
	if replace && m.Outgoing {
		var current []byte
		if b.db.QueryRow(`SELECT payload FROM synapse_messages WHERE chat=? AND id=?`, m.Chat, m.ID).Scan(&current) == nil {
			var old message
			if json.Unmarshal(current, &old) == nil && (old.Status == "read" || old.Status == "delivered" && m.Status != "read") {
				m.Status = old.Status
			}
		}
	}
	payload, err := json.Marshal(m)
	if err != nil {
		return err
	}
	query := `INSERT INTO synapse_messages(chat,id,date,payload,raw) VALUES(?,?,?,?,?) ON CONFLICT(chat,id) DO NOTHING`
	if replace {
		query = `INSERT INTO synapse_messages(chat,id,date,payload,raw) VALUES(?,?,?,?,?) ON CONFLICT(chat,id) DO UPDATE SET date=excluded.date,payload=excluded.payload,raw=excluded.raw,media=CASE WHEN excluded.raw IS NULL THEN NULL ELSE media END`
	}
	_, err = b.db.Exec(query, m.Chat, m.ID, m.Date, payload, raw)
	return err
}
func (b *bridge) listChats() ([]chat, error) {
	rows, err := b.db.Query(`SELECT c.id,c.title,m.payload FROM synapse_chats c LEFT JOIN synapse_messages m ON m.chat=c.id AND m.id=(SELECT id FROM synapse_messages WHERE chat=c.id ORDER BY date DESC,id DESC LIMIT 1) ORDER BY COALESCE(m.date,0) DESC,c.id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []chat{}
	for rows.Next() {
		var c chat
		var payload []byte
		if err = rows.Scan(&c.ID, &c.Title, &payload); err != nil {
			return nil, err
		}
		var m message
		if len(payload) > 0 {
			if err = json.Unmarshal(payload, &m); err != nil {
				return nil, err
			}
		}
		c.Date = m.Date
		c.Preview = m.Text
		c.Group = strings.HasSuffix(c.ID, "@g.us")
		if c.Preview == "" {
			if m.Kind == "photo" {
				c.Preview = "Photo"
			} else {
				c.Preview = "No messages"
			}
		}
		if c.ID == "0@s.whatsapp.net" {
			c.Title = "WhatsApp"
		}
		if c.Title == "" {
			c.Title = fallbackName(c.ID)
		}
		result = append(result, c)
	}
	return result, rows.Err()
}
func fallbackName(id string) string {
	if strings.HasSuffix(id, "@s.whatsapp.net") {
		return "+" + strings.Split(id, "@")[0]
	}
	if strings.HasSuffix(id, "@g.us") {
		return "WhatsApp group"
	}
	return "WhatsApp contact"
}
func (b *bridge) history(id string, before int64, beforeID string) ([]message, bool, error) {
	return b.historyPage(id, before, beforeID, 100)
}
func (b *bridge) historyPage(id string, before int64, beforeID string, limit int) ([]message, bool, error) {
	if limit <= 0 || limit > 100 {
		limit = 100
	}
	if before == 0 {
		before = 1 << 62
	}
	rows, err := b.db.Query(`SELECT payload FROM synapse_messages WHERE chat=? AND (date<? OR (date=? AND id<?)) ORDER BY date DESC,id DESC LIMIT ?`, id, before, before, beforeID, limit+1)
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()
	result := []message{}
	for rows.Next() {
		var data []byte
		var m message
		if err = rows.Scan(&data); err != nil {
			return nil, false, err
		}
		if err = json.Unmarshal(data, &m); err != nil {
			return nil, false, err
		}
		result = append(result, m)
	}
	more := len(result) > limit
	if more {
		result = result[:limit]
	}
	return result, more, rows.Err()
}
func (b *bridge) removeMessage(chat, id string) error {
	b.dataMutex.Lock()
	defer b.dataMutex.Unlock()
	tx, err := b.db.BeginTx(context.Background(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.Exec(`INSERT INTO synapse_changes(chat,id,payload) VALUES(?,?,NULL) ON CONFLICT(chat,id) DO UPDATE SET payload=NULL`, chat, id); err != nil {
		return err
	}
	if _, err = tx.Exec(`DELETE FROM synapse_messages WHERE chat=? AND id=?`, chat, id); err != nil {
		return err
	}
	return tx.Commit()
}

// WhatsApp can initially identify a contact by a LID and resolve its phone
// address later. Move cached rows as one transaction instead of duplicating chats.
func (b *bridge) mergeAlias(oldID, newID string) error {
	if oldID == newID {
		return nil
	}
	tx, err := b.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	rows, err := tx.Query(`SELECT id,payload FROM synapse_messages WHERE chat=?`, oldID)
	if err != nil {
		return err
	}
	type row struct {
		id      string
		payload []byte
	}
	items := []row{}
	for rows.Next() {
		var item row
		if err = rows.Scan(&item.id, &item.payload); err != nil {
			rows.Close()
			return err
		}
		items = append(items, item)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, item := range items {
		var m message
		if json.Unmarshal(item.payload, &m) != nil {
			return errors.New("storage")
		}
		m.Chat = newID
		payload, _ := json.Marshal(m)
		if _, err = tx.Exec(`INSERT OR IGNORE INTO synapse_messages(chat,id,date,payload,raw,media) SELECT ?,id,date,?,raw,media FROM synapse_messages WHERE chat=? AND id=?`, newID, payload, oldID, item.id); err != nil {
			return err
		}
	}
	for _, query := range []string{
		`INSERT OR IGNORE INTO synapse_chats(id,title) SELECT ?,title FROM synapse_chats WHERE id=?`,
		`INSERT OR IGNORE INTO synapse_changes(chat,id,payload) SELECT ?,id,payload FROM synapse_changes WHERE chat=?`,
		`UPDATE synapse_outbox SET chat=? WHERE chat=?`,
		`INSERT OR IGNORE INTO synapse_profiles(chat,data,checked) SELECT ?,data,checked FROM synapse_profiles WHERE chat=?`,
		`INSERT OR IGNORE INTO synapse_history(chat,state) SELECT ?,state FROM synapse_history WHERE chat=?`,
	} {
		if _, err = tx.Exec(query, newID, oldID); err != nil {
			return err
		}
	}
	for _, query := range []string{`DELETE FROM synapse_messages WHERE chat=?`, `DELETE FROM synapse_chats WHERE id=?`, `DELETE FROM synapse_changes WHERE chat=?`, `DELETE FROM synapse_profiles WHERE chat=?`, `DELETE FROM synapse_history WHERE chat=?`} {
		if _, err = tx.Exec(query, oldID); err != nil {
			return err
		}
	}
	return tx.Commit()
}
