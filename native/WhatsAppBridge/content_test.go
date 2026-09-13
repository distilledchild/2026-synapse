package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

func templateFixture() *waE2E.TemplateMessage {
	return &waE2E.TemplateMessage{HydratedTemplate: &waE2E.TemplateMessage_HydratedFourRowTemplate{HydratedContentText: proto.String("Recent login from a new device 👋"), HydratedFooterText: proto.String("Account notification"), Title: &waE2E.TemplateMessage_HydratedFourRowTemplate_ImageMessage{ImageMessage: &waE2E.ImageMessage{Caption: proto.String("Image caption"), FileLength: proto.Uint64(100)}}}}
}
func TestBusinessMessageContent(t *testing.T) {
	photo := templateFixture()
	cases := []struct {
		p          *waE2E.Message
		text, kind string
	}{
		{&waE2E.Message{TemplateMessage: photo}, "Recent login from a new device 👋\nAccount notification", "photo"},
		{&waE2E.Message{HighlyStructuredMessage: &waE2E.HighlyStructuredMessage{HydratedHsm: photo}}, "Recent login from a new device 👋\nAccount notification", "photo"},
		{&waE2E.Message{TemplateMessage: &waE2E.TemplateMessage{Format: &waE2E.TemplateMessage_HydratedFourRowTemplate_{HydratedFourRowTemplate: photo.GetHydratedTemplate()}}}, "Recent login from a new device 👋\nAccount notification", "photo"},
		{&waE2E.Message{InteractiveMessage: &waE2E.InteractiveMessage{Header: &waE2E.InteractiveMessage_Header{Title: proto.String("Update")}, Body: &waE2E.InteractiveMessage_Body{Text: proto.String("Your order has shipped")}}}, "Update\nYour order has shipped", "text"},
		{&waE2E.Message{ButtonsMessage: &waE2E.ButtonsMessage{ContentText: proto.String("Choose an option"), FooterText: proto.String("Thank you")}}, "Choose an option\nThank you", "text"},
		{&waE2E.Message{ListMessage: &waE2E.ListMessage{Title: proto.String("Menu"), Description: proto.String("Options")}}, "Menu\nOptions", "text"},
		{&waE2E.Message{VideoMessage: &waE2E.VideoMessage{Caption: proto.String("Find the chats that matter most")}}, "Find the chats that matter most", "video"},
	}
	for _, c := range cases {
		e := fixture("business", "")
		e.Message = c.p
		m, _, ok := normalize(e)
		if !ok || m.Text != c.text || m.Kind != c.kind {
			t.Fatalf("wrong content classification: %s", c.kind)
		}
	}
	e := fixture("unhydrated", "")
	e.Message = &waE2E.Message{HighlyStructuredMessage: &waE2E.HighlyStructuredMessage{Namespace: proto.String("PRIVATE_PROTOCOL_IDENTIFIER"), Params: []string{"NOT_DISPLAY_TEXT"}}}
	m, _, _ := normalize(e)
	if strings.Contains(m.Text, "PRIVATE") || strings.Contains(m.Text, "NOT_DISPLAY") {
		t.Fatal("protocol data displayed as text")
	}
	e.Message = &waE2E.Message{TemplateMessage: photo}
	photo.HydratedTemplate.GetImageMessage().ViewOnce = proto.Bool(true)
	m, raw, _ := normalize(e)
	if m.Kind != "notice" || raw != nil || m.HasPreview {
		t.Fatal("view-once nested media retained")
	}
}
func TestCachedUnsupportedMessagesUpgrade(t *testing.T) {
	b := testBridge(t)
	e := fixture("business", "")
	e.Message = &waE2E.Message{TemplateMessage: templateFixture()}
	m, raw, _ := normalize(e)
	m.Text = "Unsupported message · Open WhatsApp"
	m.Kind = "unsupported"
	m.HasPreview = false
	m.Outgoing = true
	m.Status = "read"
	if err := b.saveMessage(m, raw, false); err != nil {
		t.Fatal(err)
	}
	edited := m
	edited.ID = "edited"
	_ = b.saveMessage(edited, raw, false)
	change, _ := json.Marshal(object{"text": "Edited body", "kind": "text"})
	_, _ = b.db.Exec(`INSERT INTO synapse_changes VALUES(?,?,?)`, fixtureChat, "edited", change)
	deleted := m
	deleted.ID = "deleted"
	_ = b.saveMessage(deleted, raw, false)
	_ = b.removeMessage(fixtureChat, "deleted")
	if err := b.upgradeContent(); err != nil {
		t.Fatal(err)
	}
	items, _, err := b.history(fixtureChat, 0, "")
	if err != nil || len(items) != 2 {
		t.Fatal("upgrade resurrected deleted message")
	}
	for _, item := range items {
		if item.ID == "business" && (item.Kind != "photo" || !item.HasPreview || item.Status != "read" || !item.Outgoing || !strings.Contains(item.Text, "Recent login")) {
			t.Fatal("cache upgrade lost content or receipts")
		}
		if item.ID == "edited" && item.Text != "Edited body" {
			t.Fatal("upgrade replaced edited text")
		}
	}
}
func TestVideoPreviewAndNestedPhoto(t *testing.T) {
	b := testBridge(t)
	var buffer bytes.Buffer
	_ = png.Encode(&buffer, image.NewRGBA(image.Rect(0, 0, 8, 8)))
	e := fixture("video", "")
	e.Message = &waE2E.Message{VideoMessage: &waE2E.VideoMessage{Caption: proto.String("Video caption"), JPEGThumbnail: buffer.Bytes()}}
	m, raw, _ := normalize(e)
	if m.Kind != "video" || !m.HasPreview {
		t.Fatal("missing video preview")
	}
	_ = b.saveMessage(m, raw, false)
	data, err := b.photo(fixtureChat, m.ID)
	if err != nil || !bytes.Equal(data, buffer.Bytes()) {
		t.Fatal("embedded video preview could not load")
	}
	if c := content(&waE2E.Message{TemplateMessage: templateFixture()}); c.photo == nil {
		t.Fatal("nested business photo lost")
	}
}
func TestProfileCacheAndURLBoundary(t *testing.T) {
	for _, u := range []string{"http://pps.whatsapp.net/x", "https://whatsapp.net.attacker.test/x", "https://localhost/x", "https://user@pps.whatsapp.net/x", "https://pps.whatsapp.net:444/x"} {
		if profileURL(u) {
			t.Fatal("unsafe profile URL accepted")
		}
	}
	for _, u := range []string{"https://pps.whatsapp.net/photo", "https://scontent.fbcdn.net/picture"} {
		if !profileURL(u) {
			t.Fatal("valid CDN rejected")
		}
	}
	b := testBridge(t)
	_ = b.saveChat(fixtureChat, "Fixture")
	var buffer bytes.Buffer
	_ = png.Encode(&buffer, image.NewRGBA(image.Rect(0, 0, 8, 8)))
	_, _ = b.db.Exec(`INSERT INTO synapse_profiles VALUES(?,?,?)`, fixtureChat, buffer.Bytes(), time.Now().Unix())
	result, code := b.profile(fixtureChat)
	if code != "" || result["data"] == "" {
		t.Fatal("encrypted profile cache not served offline")
	}
	if b.name(types.PSAJID, "") != "WhatsApp" {
		t.Fatal("official service displayed as +0")
	}
}
func TestPhoneHistoryRequestAndCompletion(t *testing.T) {
	b := testBridge(t)
	e := fixture("oldest", "First")
	e.Info.IsFromMe = true
	b.receiveMessage(e)
	query, err := b.historyRequest(fixtureChat)
	if err != nil {
		t.Fatal(err)
	}
	req := query.GetProtocolMessage().GetPeerDataOperationRequestMessage().GetHistorySyncOnDemandRequest()
	if req.GetChatJID() != fixtureChat || req.GetOldestMsgID() != "oldest" || !req.GetOldestMsgFromMe() || req.GetOldestMsgTimestampMS() != e.Info.Timestamp.Unix() || req.GetOnDemandMsgCount() != 50 {
		t.Fatal("incorrect phone history cursor")
	}
	ch := make(chan string, 1)
	b.historyWait = map[string]chan string{fixtureChat: ch}
	c := &waHistorySync.Conversation{ID: proto.String(fixtureChat), EndOfHistoryTransfer: proto.Bool(true), EndOfHistoryTransferType: waHistorySync.Conversation_COMPLETE_BUT_MORE_MESSAGES_REMAIN_ON_PRIMARY.Enum()}
	b.finishHistory(c, false)
	if len(ch) != 0 || b.historyState(fixtureChat) != "" {
		t.Fatal("initial sync incorrectly completes phone request")
	}
	b.finishHistory(c, true)
	if <-ch != "" {
		t.Fatal("more messages remain on phone")
	}
	c.EndOfHistoryTransferType = waHistorySync.Conversation_COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY.Enum()
	b.finishHistory(c, true)
	if <-ch != "complete" || b.historyState(fixtureChat) != "complete" {
		t.Fatal("explicit end of history not retained")
	}
	c.EndOfHistoryTransferType = waHistorySync.Conversation_COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS.Enum()
	b.finishHistory(c, true)
	if <-ch != "unavailable" {
		t.Fatal("phone-only history not distinguished")
	}
}

func TestBoundedHistoryPageRemainders(t *testing.T) {
	b := testBridge(t)
	for i := 0; i < 105; i++ {
		e := fixture(fmt.Sprintf("%04d", i), "Fixture")
		m, raw, _ := normalize(e)
		if err := b.saveMessage(m, raw, false); err != nil {
			t.Fatal(err)
		}
	}
	first, more, err := b.historyPage(fixtureChat, 0, "", 49)
	if err != nil || len(first) != 49 || !more || first[0].ID != "0104" || first[48].ID != "0056" {
		t.Fatal("remaining page size not honored")
	}
	second, more, err := b.historyPage(fixtureChat, first[48].Date, first[48].ID, 49)
	if err != nil || len(second) != 49 || !more || second[0].ID != "0055" {
		t.Fatal("overflow was skipped")
	}
	last, more, err := b.historyPage(fixtureChat, second[48].Date, second[48].ID, 49)
	if err != nil || len(last) != 7 || more {
		t.Fatal("final short cache page is incorrect")
	}
	for _, limit := range []int{-1, 0, 999} {
		rows, _, err := b.historyPage(fixtureChat, 0, "", limit)
		if err != nil || len(rows) != 100 {
			t.Fatal("unsafe limit bypassed the page bound")
		}
	}
}
