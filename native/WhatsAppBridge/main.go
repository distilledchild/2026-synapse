package main

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waHistorySync"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"
	"os"
	"sync"
	"syscall"
	"time"
)

type request struct {
	ID        string `json:"id"`
	Action    string `json:"action"`
	Root      string `json:"root"`
	Key       string `json:"key"`
	Chat      string `json:"chat"`
	Limit     int    `json:"limit"`
	Before    int64  `json:"before"`
	BeforeID  string `json:"beforeID"`
	MessageID string `json:"messageID"`
	Text      string `json:"text"`
	Photo     string `json:"photo"`
	Token     string `json:"token"`
}
type bridge struct {
	db           *sql.DB
	client       *whatsmeow.Client
	ctx          context.Context
	cancel       context.CancelFunc
	output       sync.Mutex
	dirty        chan struct{}
	dataMutex    sync.Mutex
	historyMutex sync.Mutex
	historyWait  map[string]chan string
}

func (b *bridge) emit(v object) {
	b.output.Lock()
	defer b.output.Unlock()
	_ = json.NewEncoder(os.Stdout).Encode(v)
}
func (b *bridge) changed() {
	select {
	case b.dirty <- struct{}{}:
	default:
	}
}
func (b *bridge) fail() { b.emit(object{"event": "error", "error": "storage"}) }
func (b *bridge) init(r request) error {
	if b.db != nil {
		return errors.New("already initialized")
	}
	db, err := openStore(r.Root, r.Key)
	if err != nil {
		return err
	}
	b.db = db
	container := sqlstore.NewWithDB(db, "sqlite3", waLog.Noop)
	if err = container.Upgrade(b.ctx); err != nil {
		return err
	}
	device, err := container.GetFirstDevice(b.ctx)
	if err != nil {
		return err
	}
	if device.ID == nil {
		if _, err = db.Exec(`DELETE FROM synapse_messages;DELETE FROM synapse_chats;DELETE FROM synapse_changes;DELETE FROM synapse_outbox;DELETE FROM synapse_profiles;DELETE FROM synapse_history;`); err != nil {
			return err
		}
	}
	store.DeviceProps.Os = proto.String("Synapse")
	store.DeviceProps.RequireFullSync = proto.Bool(true)
	b.client = whatsmeow.NewClient(device, waLog.Noop)
	b.client.EmitAppStateEventsOnFullSync = true
	if err = b.upgradeContent(); err != nil {
		return err
	}
	b.client.AddEventHandler(b.event)
	go func() {
		for {
			select {
			case <-b.ctx.Done():
				return
			case <-b.dirty:
				timer := time.NewTimer(150 * time.Millisecond)
				select {
				case <-b.ctx.Done():
					timer.Stop()
					return
				case <-timer.C:
				}
				b.emit(object{"event": "changed"})
			}
		}
	}()
	return nil
}
func (b *bridge) connect() error {
	if b.client.Store.ID == nil {
		qr, err := b.client.GetQRChannel(b.ctx)
		if err != nil {
			return err
		}
		go func() {
			for item := range qr {
				switch item.Event {
				case "code":
					b.emit(object{"event": "qr", "code": item.Code, "seconds": int(item.Timeout.Seconds())})
				case "success":
					b.emit(object{"event": "state", "state": "syncing"})
				default:
					b.emit(object{"event": "state", "state": "pairingExpired"})
				}
			}
		}()
	}
	return b.client.ConnectContext(b.ctx)
}
func (b *bridge) handle(r request) (object, string) {
	if r.Action == "initialize" {
		if b.init(r) != nil {
			return nil, "storage"
		}
		return object{"ready": true}, ""
	}
	if b.db == nil || b.client == nil {
		return nil, "closed"
	}
	switch r.Action {
	case "connect":
		if b.connect() != nil {
			return nil, "connection"
		}
		return object{}, ""
	case "chats":
		items, err := b.listChats()
		if err != nil {
			return nil, "storage"
		}
		return object{"chats": items}, ""
	case "history":
		items, more, err := b.historyPage(r.Chat, r.Before, r.BeforeID, r.Limit)
		if err != nil {
			return nil, "storage"
		}
		return object{"messages": items, "hasMore": more, "remoteState": b.historyState(r.Chat)}, ""
	case "older":
		return b.older(r)
	case "profile":
		return b.profile(r.Chat)
	case "send":
		return b.send(r)
	case "photo":
		data, err := b.photo(r.Chat, r.MessageID)
		if err != nil {
			return nil, "photo"
		}
		return object{"data": base64.StdEncoding.EncodeToString(data)}, ""
	default:
		return nil, "unsupported"
	}
}
func main() {
	syscall.Umask(0077)
	ctx, cancel := context.WithCancel(context.Background())
	b := &bridge{ctx: ctx, cancel: cancel, dirty: make(chan struct{}, 1)}
	var workers sync.WaitGroup
	slots := make(chan struct{}, 8)
	defer func() {
		cancel()
		workers.Wait()
		if b.client != nil {
			b.client.Disconnect()
		}
		if b.db != nil {
			_ = b.db.Close()
		}
	}()
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 65536), 30*1024*1024)
	for scanner.Scan() {
		var r request
		if json.Unmarshal(scanner.Bytes(), &r) != nil || len(r.ID) > 100 {
			b.emit(object{"error": "invalid"})
			continue
		}
		if r.Action == "close" {
			b.emit(object{"id": r.ID, "ok": true})
			return
		}
		if r.Action == "initialize" || r.Action == "connect" || b.client == nil {
			b.reply(r)
			continue
		}
		slots <- struct{}{}
		workers.Add(1)
		go func(r request) { defer workers.Done(); defer func() { <-slots }(); b.reply(r) }(r)
	}
}
func (b *bridge) reply(r request) {
	result, code := b.handle(r)
	if code != "" {
		b.emit(object{"id": r.ID, "ok": false, "error": code})
		return
	}
	if result == nil {
		result = object{}
	}
	result["id"] = r.ID
	result["ok"] = true
	b.emit(result)
}
func (b *bridge) event(evt any) {
	switch e := evt.(type) {
	case *events.Connected:
		b.emit(object{"event": "state", "state": "connected"})
		b.changed()
	case *events.Disconnected:
		b.emit(object{"event": "state", "state": "disconnected"})
	case *events.LoggedOut:
		if _, err := b.db.Exec(`DELETE FROM synapse_messages;DELETE FROM synapse_chats;DELETE FROM synapse_changes;DELETE FROM synapse_outbox;DELETE FROM synapse_profiles;DELETE FROM synapse_history;`); err != nil {
			b.fail()
		}
		b.emit(object{"event": "state", "state": "loggedOut"})
	case *events.ClientOutdated:
		b.emit(object{"event": "error", "error": "outdated"})
	case *events.ConnectFailure, *events.StreamReplaced, *events.TemporaryBan:
		b.emit(object{"event": "state", "state": "disconnected"})
		b.emit(object{"event": "error", "error": "connection"})
	case *events.HistorySync:
		for _, c := range e.Data.GetConversations() {
			jid, err := parseChat(c.GetID())
			if err != nil {
				continue
			}
			jid = b.canonical(jid)
			if b.saveChat(jid.String(), b.name(jid, conversationName(c))) != nil {
				b.fail()
				return
			}
			for _, entry := range c.GetMessages() {
				m, err := b.client.ParseWebMessage(jid, entry.GetMessage())
				if err == nil {
					b.receiveMessage(m)
				}
			}
			b.finishHistory(c, e.Data.GetSyncType() == waHistorySync.HistorySync_ON_DEMAND)
		}
		b.changed()
	case *events.Message:
		b.receiveMessage(e)
		b.changed()
	case *events.Contact:
		if b.refreshName(e.JID) != nil {
			b.fail()
		}
		b.changed()
	case *events.PushName:
		if b.refreshName(e.JID) != nil {
			b.fail()
		}
		b.changed()
	case *events.Picture:
		id := b.canonical(e.JID).String()
		_, _ = b.db.Exec(`DELETE FROM synapse_profiles WHERE chat=?`, id)
		b.emit(object{"event": "profileChanged", "chat": id})
	case *events.GroupInfo:
		if e.Name != nil {
			if b.saveChat(e.JID.String(), e.Name.Name) != nil {
				b.fail()
			}
			b.changed()
		}
	case *events.Receipt:
		b.receipt(e)
		b.changed()
	}
}
