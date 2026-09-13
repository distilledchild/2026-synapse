package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

const fixtureChat = "15555550123@s.whatsapp.net"

func testBridge(t *testing.T) *bridge {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	b := &bridge{ctx: ctx, cancel: cancel, dirty: make(chan struct{}, 1)}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err = b.init(request{Root: root, Key: strings.Repeat("01", 32)}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cancel(); b.client.Disconnect(); b.db.Close() })
	return b
}
func fixture(id string, text string) *events.Message {
	return &events.Message{Info: types.MessageInfo{ID: id, Timestamp: time.Unix(1700000000, 0), MessageSource: types.MessageSource{Chat: types.NewJID("15555550123", types.DefaultUserServer)}}, Message: &waE2E.Message{Conversation: proto.String(text)}}
}
func TestEncryptedStore(t *testing.T) {
	root, _ := filepath.EvalSymlinks(t.TempDir())
	db, err := openStore(root, strings.Repeat("02", 32))
	if err != nil {
		t.Fatal(err)
	}
	secret := "SYNTHETIC-CACHE-CONTENT"
	if _, err = db.Exec(`INSERT INTO synapse_chats VALUES(?,?)`, fixtureChat, secret); err != nil {
		t.Fatal(err)
	}
	db.Close()
	raw, err := os.ReadFile(filepath.Join(root, "whatsapp.db"))
	if err != nil {
		t.Fatal(err)
	}
	if bytes.HasPrefix(raw, []byte("SQLite format")) || bytes.Contains(raw, []byte(secret)) {
		t.Fatal("plaintext in encrypted database")
	}
	if wrong, err := openStore(root, strings.Repeat("03", 32)); err == nil {
		wrong.Close()
		t.Fatal("wrong key accepted")
	}
	db, err = openStore(root, strings.Repeat("02", 32))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	var restored string
	if err = db.QueryRow(`SELECT title FROM synapse_chats`).Scan(&restored); err != nil || restored != secret {
		t.Fatal("encrypted cache did not survive reopening")
	}
	info, _ := os.Stat(filepath.Join(root, "whatsapp.db"))
	if info.Mode().Perm() != 0600 {
		t.Fatal("database not private")
	}
}
func TestStorageRejectsUnsafePathsAndKeys(t *testing.T) {
	root, _ := filepath.EvalSymlinks(t.TempDir())
	for _, key := range []string{"", "bad", strings.Repeat("zz", 32)} {
		if db, err := openStore(root, key); err == nil {
			db.Close()
			t.Fatal("bad key")
		}
	}
	link := filepath.Join(root, "alias")
	if err := os.Symlink(root, link); err != nil {
		t.Fatal(err)
	}
	if db, err := openStore(link, strings.Repeat("01", 32)); err == nil {
		db.Close()
		t.Fatal("symlink accepted")
	}
}
func TestMessageClassification(t *testing.T) {
	e := fixture("1", "한글 👋")
	m, raw, ok := normalize(e)
	if !ok || m.Text != "한글 👋" || len(raw) == 0 {
		t.Fatal("text lost")
	}
	e.Message = &waE2E.Message{}
	if _, _, ok = normalize(e); ok {
		t.Fatal("empty system message counted")
	}
	e.Message = &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{}}
	if _, _, ok = normalize(e); ok {
		t.Fatal("protocol message counted")
	}
	e = fixture("1", "PRIVATE-DISAPPEARING-CONTENT")
	e.IsViewOnce = true
	m, raw, ok = normalize(e)
	if !ok || strings.Contains(m.Text, "PRIVATE") || len(raw) > 0 || m.Kind != "notice" {
		t.Fatal("view-once content retained")
	}
	e.IsViewOnce = false
	e.IsEphemeral = true
	m, raw, _ = normalize(e)
	if strings.Contains(m.Text, "PRIVATE") || len(raw) > 0 {
		t.Fatal("ephemeral content retained")
	}
	e = fixture("2", "")
	e.Message = &waE2E.Message{ImageMessage: &waE2E.ImageMessage{Caption: proto.String("Caption")}}
	m, _, ok = normalize(e)
	if !ok || m.Kind != "photo" || m.Text != "Caption" {
		t.Fatal("photo lost")
	}
}
func TestHistoryPaginationAndDeduplication(t *testing.T) {
	b := testBridge(t)
	if b.saveChat(fixtureChat, "Jamie 한글") != nil {
		t.Fatal("chat")
	}
	for i := 0; i < 205; i++ {
		m, raw, _ := normalize(fixture(fmt.Sprintf("%04d", i), "hello"))
		if err := b.saveMessage(m, raw, false); err != nil {
			t.Fatal(err)
		}
	}
	m, raw, _ := normalize(fixture("0000", "duplicate"))
	b.saveMessage(m, raw, false)
	first, more, err := b.history(fixtureChat, 0, "")
	if err != nil || len(first) != 100 || !more {
		t.Fatal("first page")
	}
	second, more, err := b.history(fixtureChat, first[99].Date, first[99].ID)
	if err != nil || len(second) != 100 || !more || second[0].ID == first[99].ID {
		t.Fatal("equal-time cursor")
	}
	third, more, err := b.history(fixtureChat, second[99].Date, second[99].ID)
	if err != nil || len(third) != 5 || more {
		t.Fatal("last page")
	}
	if third[4].Text != "hello" {
		t.Fatal("duplicate overwrote current message")
	}
	if list, err := b.listChats(); err != nil || len(list) != 1 || list[0].Title != "Jamie 한글" {
		t.Fatal("title")
	}
}
func TestDeleteAndEditBeforeHistory(t *testing.T) {
	b := testBridge(t)
	var writers sync.WaitGroup
	for i := 0; i < 20; i++ {
		writers.Add(2)
		go func() {
			defer writers.Done()
			m, raw, _ := normalize(fixture("racing", "old history"))
			_ = b.saveMessage(m, raw, false)
		}()
		go func() { defer writers.Done(); _ = b.removeMessage(fixtureChat, "racing") }()
	}
	writers.Wait()
	rows, _, err := b.history(fixtureChat, 0, "")
	if err != nil || len(rows) != 0 {
		t.Fatal("delete raced with history and resurrected a message")
	}

	if err := b.removeMessage(fixtureChat, "1"); err != nil {
		t.Fatal(err)
	}
	m, raw, _ := normalize(fixture("1", "deleted original"))
	b.saveMessage(m, raw, false)
	page, _, _ := b.history(fixtureChat, 0, "")
	if len(page) != 0 {
		t.Fatal("deleted history resurrected")
	}
	edit := fixture("edit", "")
	edit.Message = &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{Type: waE2E.ProtocolMessage_MESSAGE_EDIT.Enum(), Key: &waCommon.MessageKey{ID: proto.String("2")}, EditedMessage: &waE2E.Message{Conversation: proto.String("edited")}}}
	b.receiveMessage(edit)
	m, raw, _ = normalize(fixture("2", "original"))
	if err := b.saveMessage(m, raw, false); err != nil {
		t.Fatal(err)
	}
	page, _, _ = b.history(fixtureChat, 0, "")
	if len(page) != 1 || page[0].Text != "edited" || page[0].Date != 1700000000 {
		t.Fatal("early edit lost")
	}
	b.removeMessage(fixtureChat, "2")
	b.receiveMessage(edit)
	b.saveMessage(m, raw, false)
	page, _, _ = b.history(fixtureChat, 0, "")
	if len(page) != 0 {
		t.Fatal("edit resurrected deletion")
	}
}
func TestReceiptStatusDoesNotRegress(t *testing.T) {
	b := testBridge(t)
	m, raw, _ := normalize(fixture("1", "hello"))
	m.Outgoing = true
	m.Status = "read"
	b.saveMessage(m, raw, false)
	m.Status = "sent"
	b.saveMessage(m, raw, true)
	page, _, _ := b.history(fixtureChat, 0, "")
	if page[0].Status != "read" {
		t.Fatal("read receipt regressed")
	}
}
func TestAliasMergesHistoryAndDeletion(t *testing.T) {
	b := testBridge(t)
	old := "999999@lid"
	b.saveChat(old, "Jamie")
	b.saveChat(fixtureChat, "Saved Jamie")
	m, raw, _ := normalize(fixture("1", "hello"))
	m.Chat = old
	b.saveMessage(m, raw, false)
	b.removeMessage(old, "deleted")
	if err := b.mergeAlias(old, fixtureChat); err != nil {
		t.Fatal(err)
	}
	list, _ := b.listChats()
	page, _, _ := b.history(fixtureChat, 0, "")
	if len(list) != 1 || list[0].Title != "Saved Jamie" || len(page) != 1 || page[0].Chat != fixtureChat {
		t.Fatal("alias duplication")
	}
	m.ID = "deleted"
	m.Chat = fixtureChat
	b.saveMessage(m, raw, false)
	page, _, _ = b.history(fixtureChat, 0, "")
	if len(page) != 1 {
		t.Fatal("alias lost tombstone")
	}
}
func TestProtocolNeverReturnsRawErrors(t *testing.T) {
	b := testBridge(t)
	_, code := b.handle(request{Action: "invalid-SENSITIVE"})
	if code != "unsupported" {
		t.Fatal("unexpected error")
	}
	result, code := b.handle(request{Action: "history", Chat: fixtureChat})
	if code != "" {
		t.Fatal("history")
	}
	encoded, _ := json.Marshal(result)
	if bytes.Contains(encoded, []byte("key")) {
		t.Fatal("key in response")
	}
}
func TestTargetsAndImageValidation(t *testing.T) {
	for _, id := range []string{"status@broadcast", "1@newsletter", "1@evil", "../../@lid", "1@s.whatsapp.net\n"} {
		if supportedChat(id) {
			t.Fatal("invalid target")
		}
	}
	for _, id := range []string{fixtureChat, "123@lid", "123-456@g.us"} {
		if !supportedChat(id) {
			t.Fatal("valid target")
		}
	}
	for _, data := range [][]byte{nil, []byte("not a photo"), make([]byte, 20*1024*1024+1)} {
		if _, _, _, ok := validImage(data); ok {
			t.Fatal("invalid photo")
		}
	}
}

func TestPhotoCacheIsEncryptedAndReadable(t *testing.T) {
	b := testBridge(t)
	var imageBytes bytes.Buffer
	if err := png.Encode(&imageBytes, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	data := imageBytes.Bytes()
	mime, w, h, ok := validImage(data)
	if !ok || mime != "image/png" || w != 8 || h != 8 {
		t.Fatal("valid PNG rejected")
	}
	m, raw, _ := normalize(fixture("photo", "caption"))
	m.Kind = "photo"
	if err := b.saveMessage(m, raw, false); err != nil {
		t.Fatal(err)
	}
	if _, err := b.db.Exec(`UPDATE synapse_messages SET media=? WHERE chat=? AND id=?`, data, m.Chat, m.ID); err != nil {
		t.Fatal(err)
	}
	restored, err := b.photo(m.Chat, m.ID)
	if err != nil || !bytes.Equal(restored, data) {
		t.Fatal("photo cache changed content")
	}
}
