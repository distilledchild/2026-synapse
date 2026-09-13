package main

import (
	"encoding/json"
	"strings"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

// Read display fields only. Template identifiers, tokens and native-flow JSON are
// protocol data, not text to display to the user.
type displayContent struct {
	text      string
	photo     *waE2E.ImageMessage
	video     *waE2E.VideoMessage
	thumbnail []byte
	kind      string
}

func lines(parts ...string) string {
	out := []string{}
	for _, p := range parts {
		if strings.TrimSpace(p) != "" {
			out = append(out, p)
		}
	}
	return strings.Join(out, "\n")
}
func templateContent(t *waE2E.TemplateMessage) displayContent {
	if t == nil {
		return displayContent{}
	}
	h := t.GetHydratedTemplate()
	if h == nil {
		h = t.GetHydratedFourRowTemplate()
	}
	if h != nil {
		c := displayContent{text: lines(h.GetHydratedTitleText(), h.GetHydratedContentText(), h.GetHydratedFooterText()), photo: h.GetImageMessage(), video: h.GetVideoMessage()}
		for _, b := range h.GetHydratedButtons() {
			c.text = lines(c.text, b.GetQuickReplyButton().GetDisplayText(), b.GetUrlButton().GetDisplayText(), b.GetCallButton().GetDisplayText())
		}
		return c
	}
	if i := t.GetInteractiveMessageTemplate(); i != nil {
		return interactiveContent(i, 0)
	}
	// Unhydrated HSM contains localization keys, not the rendered message body.
	return displayContent{}
}
func interactiveContent(i *waE2E.InteractiveMessage, depth int) displayContent {
	if i == nil || depth > 4 {
		return displayContent{}
	}
	h := i.GetHeader()
	c := displayContent{text: lines(h.GetTitle(), h.GetSubtitle(), i.GetBody().GetText(), i.GetFooter().GetText()), photo: h.GetImageMessage(), video: h.GetVideoMessage(), thumbnail: h.GetJPEGThumbnail()}
	for _, card := range i.GetCarouselMessage().GetCards() {
		sub := interactiveContent(card, depth+1)
		c.text = lines(c.text, sub.text)
		if c.photo == nil && c.video == nil && len(c.thumbnail) == 0 {
			c.photo, c.video, c.thumbnail = sub.photo, sub.video, sub.thumbnail
		}
	}
	return c
}
func content(p *waE2E.Message) displayContent {
	c := displayContent{text: p.GetConversation(), photo: p.GetImageMessage(), video: p.GetVideoMessage()}
	if c.text == "" {
		c.text = p.GetExtendedTextMessage().GetText()
	}
	if t := p.GetTemplateMessage(); t != nil {
		c = templateContent(t)
	}
	if t := p.GetHighlyStructuredMessage().GetHydratedHsm(); t != nil {
		c = templateContent(t)
	}
	if i := p.GetInteractiveMessage(); i != nil {
		c = interactiveContent(i, 0)
	}
	if b := p.GetButtonsMessage(); b != nil {
		c = displayContent{text: lines(b.GetText(), b.GetContentText(), b.GetFooterText()), photo: b.GetImageMessage(), video: b.GetVideoMessage()}
		for _, button := range b.GetButtons() {
			c.text = lines(c.text, button.GetButtonText().GetDisplayText())
		}
	}
	if l := p.GetListMessage(); l != nil {
		c.text = lines(l.GetTitle(), l.GetDescription(), l.GetFooterText(), l.GetButtonText())
	}
	if b := p.GetButtonsResponseMessage(); b != nil {
		c.text = b.GetSelectedDisplayText()
	}
	if b := p.GetTemplateButtonReplyMessage(); b != nil {
		c.text = b.GetSelectedDisplayText()
	}
	if l := p.GetListResponseMessage(); l != nil {
		c.text = lines(l.GetTitle(), l.GetDescription())
	}
	if d := p.GetDocumentMessage(); d != nil {
		c.text = lines(d.GetCaption(), d.GetTitle(), d.GetFileName())
		c.kind = "document"
	}
	if p.GetAudioMessage() != nil {
		c.kind = "audio"
	}
	if p.GetStickerMessage() != nil {
		c.kind = "sticker"
	}
	if p.GetContactMessage() != nil {
		c.text = p.GetContactMessage().GetDisplayName()
		c.kind = "contact"
	}
	if c.photo != nil {
		if c.text == "" {
			c.text = c.photo.GetCaption()
		}
		c.kind = "photo"
	}
	if c.video != nil {
		if c.text == "" {
			c.text = c.video.GetCaption()
		}
		c.kind = "video"
		c.thumbnail = c.video.GetJPEGThumbnail()
	}
	if len(c.thumbnail) > 0 && c.kind == "" {
		c.kind = "preview"
	}
	return c
}

// Reinterpret the encrypted 0.4.0 cache in place, so upgrading does not require
// unlinking the phone. saveMessage reapplies edits/tombstones and keeps receipts.
func (b *bridge) upgradeContent() error {
	var cursor int64
	for {
		rows, err := b.db.Query(`SELECT rowid,payload,raw FROM synapse_messages WHERE rowid>? AND raw IS NOT NULL ORDER BY rowid LIMIT 100`, cursor)
		if err != nil {
			return err
		}
		type entry struct {
			row          int64
			payload, raw []byte
		}
		batch := []entry{}
		for rows.Next() {
			var e entry
			if err = rows.Scan(&e.row, &e.payload, &e.raw); err != nil {
				rows.Close()
				return err
			}
			batch = append(batch, e)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return err
		}
		if len(batch) == 0 {
			return nil
		}
		for _, e := range batch {
			cursor = e.row
			var old message
			var p waE2E.Message
			if json.Unmarshal(e.payload, &old) != nil || proto.Unmarshal(e.raw, &p) != nil {
				continue
			}
			jid, err := parseChat(old.Chat)
			if err != nil {
				continue
			}
			updated, raw, ok := normalize(&events.Message{Info: types.MessageInfo{MessageSource: types.MessageSource{Chat: jid}, ID: old.ID, Timestamp: time.Unix(old.Date, 0)}, Message: &p})
			if !ok {
				continue
			}
			old.Text, old.Kind, old.HasPreview = updated.Text, updated.Kind, updated.HasPreview
			if err = b.saveMessage(old, raw, true); err != nil {
				return err
			}
		}
	}
}
