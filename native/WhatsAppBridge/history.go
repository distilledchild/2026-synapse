package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/types"
)

func (b *bridge) historyState(chat string) string {
	var state string
	_ = b.db.QueryRow(`SELECT state FROM synapse_history WHERE chat=?`, chat).Scan(&state)
	return state
}
func (b *bridge) finishHistory(c *waHistorySync.Conversation, onDemand bool) {
	jid, err := parseChat(c.GetID())
	if err != nil {
		return
	}
	id := b.canonical(jid).String()
	state := ""
	if c.EndOfHistoryTransferType != nil {
		switch c.GetEndOfHistoryTransferType() {
		case waHistorySync.Conversation_COMPLETE_AND_NO_MORE_MESSAGE_REMAIN_ON_PRIMARY:
			state = "complete"
		case waHistorySync.Conversation_COMPLETE_ON_DEMAND_SYNC_WITH_MORE_MSG_ON_PRIMARY_BUT_NO_ACCESS:
			state = "unavailable"
		}
	}
	if state != "" {
		if _, err = b.db.Exec(`INSERT INTO synapse_history(chat,state) VALUES(?,?) ON CONFLICT(chat) DO UPDATE SET state=excluded.state`, id, state); err != nil {
			b.fail()
		}
	}
	if !onDemand {
		return
	}
	b.historyMutex.Lock()
	defer b.historyMutex.Unlock()
	if result := b.historyWait[id]; result != nil {
		select {
		case result <- state:
		default:
		}
	}
}
func (b *bridge) historyRequest(chat string) (*waE2E.Message, error) {
	jid, err := parseChat(chat)
	if err != nil {
		return nil, err
	}
	var data []byte
	if err = b.db.QueryRow(`SELECT payload FROM synapse_messages WHERE chat=? ORDER BY date,id LIMIT 1`, chat).Scan(&data); err != nil {
		return nil, err
	}
	var oldest message
	if json.Unmarshal(data, &oldest) != nil || oldest.ID == "" {
		return nil, errors.New("storage")
	}
	return b.client.BuildHistorySyncRequest(&types.MessageInfo{MessageSource: types.MessageSource{Chat: jid, IsFromMe: oldest.Outgoing}, ID: oldest.ID, Timestamp: time.Unix(oldest.Date, 0)}, 50), nil
}
func (b *bridge) older(r request) (object, string) {
	if !b.client.IsConnected() || !b.client.IsLoggedIn() {
		return nil, "connection"
	}
	query, err := b.historyRequest(r.Chat)
	if err != nil {
		return nil, "target"
	}
	state := b.historyState(r.Chat)
	if state != "complete" && state != "unavailable" {
		result := make(chan string, 1)
		b.historyMutex.Lock()
		if b.historyWait == nil {
			b.historyWait = make(map[string]chan string)
		}
		if b.historyWait[r.Chat] != nil {
			b.historyMutex.Unlock()
			return nil, "historyBusy"
		}
		b.historyWait[r.Chat] = result
		b.historyMutex.Unlock()
		defer func() { b.historyMutex.Lock(); delete(b.historyWait, r.Chat); b.historyMutex.Unlock() }()
		ctx, cancel := context.WithTimeout(b.ctx, 55*time.Second)
		defer cancel()
		// A peer protocol request goes only to the user's own primary phone. It does
		// not create or send a chat message to the conversation's participant.
		if _, err = b.client.SendPeerMessage(ctx, query); err != nil {
			return nil, "historyTimeout"
		}
		select {
		case state = <-result:
		case <-ctx.Done():
			return nil, "historyTimeout"
		}
	}
	items, more, err := b.historyPage(r.Chat, r.Before, r.BeforeID, r.Limit)
	if err != nil {
		return nil, "storage"
	}
	if state == "" && len(items) == 0 {
		state = "noAdditional"
	}
	return object{"messages": items, "hasMore": more, "remoteState": state}, ""
}

func conversationName(c *waHistorySync.Conversation) string {
	if c.GetDisplayName() != "" {
		return c.GetDisplayName()
	}
	return c.GetName()
}
