package caldav

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"pulsar_shell/internal/atomicwrite"
)

// Store is the calendar's offline state in ~/.local/state/PulsarShell/calendar:
//
//	account.json  server, username, password, default calendars (mode 600)
//	cache.json    what the flyout shows: calendars, events, todos, sync status
//	pending.json  changes made offline, sent on the next successful sync
type Store struct {
	Dir     string
	lock    *os.File
	Account Account
	Cache   Cache
	Pending []Op
}

// Account is the saved login. Only this program reads it.
type Account struct {
	URL      string `json:"url"`
	Username string `json:"username"`
	Password string `json:"password"`
}

// Cache is read by Quickshell (no password in here).
type Cache struct {
	SignedIn  bool              `json:"signedIn"`
	URL       string            `json:"url"`
	Username  string            `json:"username"`
	Calendars []Calendar        `json:"calendars"`
	Defaults  Defaults          `json:"defaults"`
	Events    []Event           `json:"events"`
	Todos     []Todo            `json:"todos"`
	LastSync  string            `json:"lastSync"`
	LastError string            `json:"lastError"`
	Pending   int               `json:"pending"`
	Raw       map[string]string `json:"raw"` // todo href -> .ics, for offline edits
}

// Defaults are the calendars new events and todos go to.
type Defaults struct {
	Events string `json:"events"`
	Todos  string `json:"todos"`
}

// Op is a queued change.
type Op struct {
	Kind     string `json:"kind"` // "create" or "set-todo"
	Href     string `json:"href"`
	Calendar string `json:"calendar"`
	ICS      string `json:"ics,omitempty"`
	Done     bool   `json:"done,omitempty"`
}

// DefaultDir is $XDG_STATE_HOME/PulsarShell/calendar.
func DefaultDir() (string, error) {
	base := os.Getenv("XDG_STATE_HOME")
	if base == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		base = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(base, "PulsarShell", "calendar"), nil
}

// Open locks the state directory (one helper at a time) and loads it.
func Open(dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return nil, err
	}
	lf, err := os.OpenFile(filepath.Join(dir, ".lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		lf.Close()
		return nil, err
	}
	s := &Store{Dir: dir, lock: lf}
	readJSON(filepath.Join(dir, "account.json"), &s.Account)
	readJSON(filepath.Join(dir, "cache.json"), &s.Cache)
	readJSON(filepath.Join(dir, "pending.json"), &s.Pending)
	if s.Cache.Raw == nil {
		s.Cache.Raw = map[string]string{}
	}
	return s, nil
}

// Close unlocks the directory.
func (s *Store) Close() { s.lock.Close() }

func readJSON(path string, v any) {
	if data, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(data, v)
	}
}

func writeJSON(path string, v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return atomicwrite.WriteMode(path, append(data, '\n'), "."+filepath.Base(path)+"-*.tmp", 0o600)
}

// Save writes everything back.
func (s *Store) Save() error {
	s.Cache.Pending = len(s.Pending)
	if err := writeJSON(filepath.Join(s.Dir, "account.json"), s.Account); err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(s.Dir, "pending.json"), s.Pending); err != nil {
		return err
	}
	return writeJSON(filepath.Join(s.Dir, "cache.json"), s.Cache)
}

// Reset forgets the account, cache and queue (sign out).
func (s *Store) Reset() error {
	s.Account, s.Cache, s.Pending = Account{}, Cache{Raw: map[string]string{}}, nil
	return s.Save()
}

func (s *Store) client() (*Client, error) {
	if s.Account.URL == "" {
		return nil, errors.New("not signed in")
	}
	return NewClient(s.Account.URL, s.Account.Username, s.Account.Password)
}

func (s *Store) calendar(href string) (Calendar, bool) {
	for _, c := range s.Cache.Calendars {
		if c.Href == href {
			return c, true
		}
	}
	return Calendar{}, false
}

// Window is the range of events kept offline: from the start of the month
// three months back to thirteen months ahead.
func Window(now time.Time) (time.Time, time.Time) {
	first := time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, time.Local)
	return first.AddDate(0, -3, 0), first.AddDate(0, 13, 0)
}

// ---- Sign in ----

// Login discovers the calendars, saves the account and does a first sync.
func (s *Store) Login(server, user, pass string) error {
	c, err := NewClient(server, user, pass)
	if err != nil {
		return err
	}
	cals, err := c.Discover()
	if err != nil {
		return err
	}
	s.Account = Account{URL: c.base.String(), Username: user, Password: pass}
	s.Pending = nil
	s.Cache = Cache{SignedIn: true, URL: s.Account.URL, Username: user, Calendars: cals, Raw: map[string]string{}}
	for _, cal := range cals {
		if cal.Events && s.Cache.Defaults.Events == "" {
			s.Cache.Defaults.Events = cal.Href
		}
		if cal.Todos && s.Cache.Defaults.Todos == "" {
			s.Cache.Defaults.Todos = cal.Href
		}
	}
	return s.Sync()
}

// ---- Sync ----

// Sync sends queued changes, then (if that worked) fetches everything again.
// Errors are also recorded in the cache's lastError for the flyout.
func (s *Store) Sync() error {
	err := s.sync()
	if err != nil {
		s.Cache.LastError = err.Error()
	} else {
		s.Cache.LastError = ""
	}
	if saveErr := s.Save(); saveErr != nil && err == nil {
		err = saveErr
	}
	return err
}

func (s *Store) sync() error {
	c, err := s.client()
	if err != nil {
		return err
	}
	if err := s.push(c); err != nil {
		return err
	}

	// Refresh the calendar list (names/colors may have changed); keep the
	// old one if that fails for a reason other than being offline.
	if cals, err := c.Discover(); err == nil {
		s.Cache.Calendars = cals
	} else if IsOffline(err) {
		return fmt.Errorf("offline: %w", err)
	}

	from, to := Window(time.Now())
	var events []Event
	var todos []Todo
	raw := map[string]string{}
	for _, cal := range s.Cache.Calendars {
		if cal.Events {
			objs, err := c.Events(cal.Href, from, to)
			if err != nil {
				return fmt.Errorf("%s: %w", cal.Name, err)
			}
			for _, o := range objs {
				events = append(events, ExpandEvents(o, cal.Href, from, to)...)
			}
		}
		if cal.Todos {
			objs, err := c.Todos(cal.Href)
			if err != nil {
				return fmt.Errorf("%s: %w", cal.Name, err)
			}
			for _, o := range objs {
				if t, ok := TodoFrom(o, cal.Href); ok {
					todos = append(todos, t)
					raw[o.Href] = o.Data
				}
			}
		}
	}
	SortEvents(events)
	s.Cache.Events, s.Cache.Todos, s.Cache.Raw = events, todos, raw
	s.Cache.SignedIn = true
	s.Cache.LastSync = time.Now().Format(time.RFC3339)
	// Changes still queued (none after a full push) stay visible.
	for _, op := range s.Pending {
		s.applyLocal(op)
	}
	return nil
}

// push sends queued changes in order. Unreachable server: keep them all and
// stop. A change the server rejects for good is dropped and reported.
func (s *Store) push(c *Client) error {
	var rejected []string
	for len(s.Pending) > 0 {
		op := s.Pending[0]
		err := s.send(c, op)
		if err != nil && IsOffline(err) {
			return fmt.Errorf("offline, %d change(s) waiting: %w", len(s.Pending), err)
		}
		var he *HTTPError
		if err != nil && errors.As(err, &he) && he.Status >= 500 {
			return fmt.Errorf("server error, %d change(s) waiting: %w", len(s.Pending), err)
		}
		if err != nil {
			rejected = append(rejected, err.Error())
		}
		s.Pending = s.Pending[1:]
		_ = s.Save()
	}
	if len(rejected) > 0 {
		return fmt.Errorf("the server rejected a change: %s", strings.Join(rejected, "; "))
	}
	return nil
}

func (s *Store) send(c *Client, op Op) error {
	switch op.Kind {
	case "create":
		_, err := c.Put(op.Href, op.ICS, "")
		if errors.Is(err, ErrConflict) {
			return nil // already there (sent before, reply lost)
		}
		return err
	case "set-todo":
		data, etag := s.Cache.Raw[op.Href], ""
		for _, t := range s.Cache.Todos {
			if t.Href == op.Href {
				etag = t.ETag
			}
		}
		for attempt := 0; attempt < 2; attempt++ {
			if data == "" || etag == "" || attempt == 1 {
				obj, err := c.Get(op.Href)
				if err != nil {
					return err
				}
				data, etag = obj.Data, obj.ETag
			}
			updated, err := SetTodoDone(data, op.Done)
			if err != nil {
				return err
			}
			_, err = c.Put(op.Href, updated, etag)
			if errors.Is(err, ErrConflict) {
				continue // changed on the server: re-read and apply again
			}
			return err
		}
		return fmt.Errorf("todo kept changing on the server")
	}
	return fmt.Errorf("unknown change %q", op.Kind)
}

// applyLocal shows a queued change in the cache before it reaches the server.
func (s *Store) applyLocal(op Op) {
	switch op.Kind {
	case "create":
		obj := Object{Href: op.Href, Data: op.ICS}
		from, to := Window(time.Now())
		for _, e := range ExpandEvents(obj, op.Calendar, from, to) {
			e.Pending = true
			s.Cache.Events = append(s.Cache.Events, e)
		}
		SortEvents(s.Cache.Events)
		if t, ok := TodoFrom(obj, op.Calendar); ok {
			t.Pending = true
			s.Cache.Todos = append(s.Cache.Todos, t)
			s.Cache.Raw[op.Href] = op.ICS
		}
	case "set-todo":
		for i := range s.Cache.Todos {
			if s.Cache.Todos[i].Href == op.Href {
				s.Cache.Todos[i].Completed = op.Done
				s.Cache.Todos[i].Pending = true
			}
		}
	}
}

// queue records a change, shows it, and tries to send it right away.
// Offline is not an error: the change waits for the next sync.
func (s *Store) queue(op Op) error {
	s.Pending = append(s.Pending, op)
	s.applyLocal(op)
	if err := s.Save(); err != nil {
		return err
	}
	if err := s.Sync(); err != nil && !strings.HasPrefix(err.Error(), "offline") && !strings.HasPrefix(err.Error(), "server error") {
		return err
	}
	return nil
}

// ---- Changes ----

func objectHref(calendar, uid string) string {
	name := strings.NewReplacer("@", "-", "/", "-").Replace(uid)
	return strings.TrimSuffix(calendar, "/") + "/" + name + ".ics"
}

// AddEvent queues a new event in the given (or default) calendar.
func (s *Store) AddEvent(calendar, summary, location string, start, end time.Time, allDay bool) error {
	if calendar == "" {
		calendar = s.Cache.Defaults.Events
	}
	if cal, ok := s.calendar(calendar); !ok || !cal.Events {
		return fmt.Errorf("no calendar for events (pick one in settings)")
	}
	uid := NewUID()
	ics, err := NewEventICS(uid, summary, location, start, end, allDay)
	if err != nil {
		return err
	}
	return s.queue(Op{Kind: "create", Href: objectHref(calendar, uid), Calendar: calendar, ICS: ics})
}

// AddTodo queues a new todo in the given (or default) calendar.
func (s *Store) AddTodo(calendar, summary string, due time.Time, dueAllDay bool) error {
	if calendar == "" {
		calendar = s.Cache.Defaults.Todos
	}
	if cal, ok := s.calendar(calendar); !ok || !cal.Todos {
		return fmt.Errorf("no calendar for todos (pick one in settings)")
	}
	uid := NewUID()
	ics, err := NewTodoICS(uid, summary, due, dueAllDay)
	if err != nil {
		return err
	}
	return s.queue(Op{Kind: "create", Href: objectHref(calendar, uid), Calendar: calendar, ICS: ics})
}

// SetTodo queues checking a todo off (or back on).
func (s *Store) SetTodo(href string, done bool) error {
	for _, t := range s.Cache.Todos {
		if t.Href == href {
			// Undo a not-yet-sent change instead of queueing its opposite.
			for i, op := range s.Pending {
				if op.Kind == "set-todo" && op.Href == href {
					s.Pending = append(s.Pending[:i], s.Pending[i+1:]...)
					break
				}
			}
			return s.queue(Op{Kind: "set-todo", Href: href, Calendar: t.Calendar, Done: done})
		}
	}
	return fmt.Errorf("todo not found")
}

// SetDefaults chooses the calendars new events and todos go to.
func (s *Store) SetDefaults(events, todos string) error {
	if events != "" {
		s.Cache.Defaults.Events = events
	}
	if todos != "" {
		s.Cache.Defaults.Todos = todos
	}
	return s.Save()
}
