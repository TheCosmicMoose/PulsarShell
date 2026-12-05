// Command caldav (installed as pulsar-caldav) syncs a CalDAV calendar for the
// Quickshell calendar flyout. Everything is cached in
// $XDG_STATE_HOME/PulsarShell/calendar so the flyout works offline; changes
// made offline are queued and sent on the next successful sync.
//
// Usage:
//
//	pulsar-caldav login --url URL --user NAME      (password on stdin)
//	pulsar-caldav logout
//	pulsar-caldav sync
//	pulsar-caldav add-event --summary TEXT --date YYYY-MM-DD [--start HH:MM --end HH:MM]
//	                        [--location TEXT] [--calendar HREF]
//	pulsar-caldav add-todo  --summary TEXT [--due YYYY-MM-DD] [--calendar HREF]
//	pulsar-caldav set-todo  --href HREF --done=true|false
//	pulsar-caldav set-defaults [--events HREF] [--todos HREF]
//
// Without --start, an event is all-day. Errors go to stderr (exit status 1)
// and into cache.json's lastError.
package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"os"
	"strings"
	"time"

	"pulsar_shell/internal/caldav"
)

func fail(err error) {
	fmt.Fprintln(os.Stderr, "error:", err)
	os.Exit(1)
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: pulsar-caldav login|logout|sync|add-event|add-todo|set-todo|set-defaults [flags]")
	os.Exit(2)
}

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	cmd, args := os.Args[1], os.Args[2:]
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)

	server := fs.String("url", "", "CalDAV server URL")
	user := fs.String("user", "", "username")
	summary := fs.String("summary", "", "title")
	date := fs.String("date", "", "event date, YYYY-MM-DD")
	startT := fs.String("start", "", "start time, HH:MM (omit for all-day)")
	endT := fs.String("end", "", "end time, HH:MM")
	location := fs.String("location", "", "event location")
	due := fs.String("due", "", "todo due date, YYYY-MM-DD")
	calendar := fs.String("calendar", "", "calendar href (default: the one set in settings)")
	href := fs.String("href", "", "todo href")
	done := fs.Bool("done", true, "mark done (false: not done)")
	events := fs.String("events", "", "default calendar for events")
	todos := fs.String("todos", "", "default calendar for todos")
	_ = fs.Parse(args)

	dir, err := caldav.DefaultDir()
	if err != nil {
		fail(err)
	}
	st, err := caldav.Open(dir)
	if err != nil {
		fail(err)
	}
	defer st.Close()

	switch cmd {
	case "login":
		var pass string
		pass, err = bufio.NewReader(os.Stdin).ReadString('\n')
		if err != nil && pass == "" {
			fail(errors.New("password expected on stdin"))
		}
		pass = strings.TrimRight(pass, "\r\n")
		if *server == "" || *user == "" {
			fail(errors.New("--url and --user are required"))
		}
		err = st.Login(*server, *user, pass)
	case "logout":
		err = st.Reset()
	case "sync":
		err = st.Sync()
	case "add-event":
		err = addEvent(st, *summary, *date, *startT, *endT, *location, *calendar)
	case "add-todo":
		err = addTodo(st, *summary, *due, *calendar)
	case "set-todo":
		if *href == "" {
			fail(errors.New("--href is required"))
		}
		err = st.SetTodo(*href, *done)
	case "set-defaults":
		err = st.SetDefaults(*events, *todos)
	default:
		usage()
	}
	if err != nil {
		fail(err)
	}
}

func parseDate(s string) (time.Time, error) {
	t, err := time.ParseInLocation("2006-01-02", strings.TrimSpace(s), time.Local)
	if err != nil {
		return time.Time{}, fmt.Errorf("date %q: use YYYY-MM-DD", s)
	}
	return t, nil
}

func parseClock(day time.Time, s string) (time.Time, error) {
	t, err := time.ParseInLocation("15:04", strings.TrimSpace(s), time.Local)
	if err != nil {
		return time.Time{}, fmt.Errorf("time %q: use HH:MM (24-hour)", s)
	}
	return time.Date(day.Year(), day.Month(), day.Day(), t.Hour(), t.Minute(), 0, 0, time.Local), nil
}

func addEvent(st *caldav.Store, summary, date, start, end, location, calendar string) error {
	summary = strings.TrimSpace(summary)
	if summary == "" {
		return errors.New("an event needs a title")
	}
	day, err := parseDate(date)
	if err != nil {
		return err
	}
	if start == "" {
		return st.AddEvent(calendar, summary, location, day, day.AddDate(0, 0, 1), true)
	}
	s, err := parseClock(day, start)
	if err != nil {
		return err
	}
	e := s.Add(time.Hour)
	if end != "" {
		if e, err = parseClock(day, end); err != nil {
			return err
		}
		if !e.After(s) {
			e = e.AddDate(0, 0, 1) // ends after midnight
		}
	}
	return st.AddEvent(calendar, summary, location, s, e, false)
}

func addTodo(st *caldav.Store, summary, due, calendar string) error {
	summary = strings.TrimSpace(summary)
	if summary == "" {
		return errors.New("a todo needs a title")
	}
	var d time.Time
	if due != "" {
		var err error
		if d, err = parseDate(due); err != nil {
			return err
		}
	}
	return st.AddTodo(calendar, summary, d, true)
}
