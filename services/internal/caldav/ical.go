package caldav

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/emersion/go-ical"
	"github.com/teambition/rrule-go"
)

// Event is one occurrence of an event, as the flyout shows it.
// All-day events use "YYYY-MM-DD" (End exclusive); others RFC 3339 local time.
type Event struct {
	UID      string `json:"uid"`
	Href     string `json:"href"`
	Calendar string `json:"calendar"`
	Summary  string `json:"summary"`
	Location string `json:"location"`
	Start    string `json:"start"`
	End      string `json:"end"`
	AllDay   bool   `json:"allDay"`
	Pending  bool   `json:"pending"`
}

// Todo is one task. Due is "YYYY-MM-DD" (DueAllDay) or RFC 3339, or "".
type Todo struct {
	UID       string `json:"uid"`
	Href      string `json:"href"`
	ETag      string `json:"etag"`
	Calendar  string `json:"calendar"`
	Summary   string `json:"summary"`
	Due       string `json:"due"`
	DueAllDay bool   `json:"dueAllDay"`
	Completed bool   `json:"completed"`
	Priority  int    `json:"priority"`
	Pending   bool   `json:"pending"`
}

func parse(data string) (*ical.Calendar, error) {
	return ical.NewDecoder(strings.NewReader(data)).Decode()
}

func encode(cal *ical.Calendar) (string, error) {
	var b strings.Builder
	if err := ical.NewEncoder(&b).Encode(cal); err != nil {
		return "", err
	}
	return b.String(), nil
}

// propTime parses a DATE or DATE-TIME property. Unknown TZIDs (e.g. Windows
// zone names) fall back to local time instead of failing.
func propTime(p *ical.Prop) (t time.Time, allDay bool, ok bool) {
	if p == nil || p.Value == "" {
		return time.Time{}, false, false
	}
	allDay = p.ValueType() == ical.ValueDate || (p.ValueType() == ical.ValueDefault && len(p.Value) == 8)
	t, err := p.DateTime(time.Local)
	if err != nil {
		q := *p
		q.Params = ical.Params{}
		for k, v := range p.Params {
			if k != ical.PropTimezoneID {
				q.Params[k] = v
			}
		}
		if t, err = q.DateTime(time.Local); err != nil {
			return time.Time{}, false, false
		}
	}
	return t, allDay, true
}

func text(comp *ical.Component, name string) string {
	s, _ := comp.Props.Text(name)
	return strings.TrimSpace(s)
}

func formatTime(t time.Time, allDay bool) string {
	if allDay {
		return t.Format("2006-01-02")
	}
	return t.Local().Format(time.RFC3339)
}

// span returns a component's start, end and whether it's all-day.
func span(comp *ical.Component) (start, end time.Time, allDay, ok bool) {
	start, allDay, ok = propTime(comp.Props.Get(ical.PropDateTimeStart))
	if !ok {
		return
	}
	if e, _, eok := propTime(comp.Props.Get(ical.PropDateTimeEnd)); eok {
		end = e
	} else if d := comp.Props.Get(ical.PropDuration); d != nil {
		if dur, err := d.Duration(); err == nil {
			end = start.Add(dur)
		}
	}
	if end.IsZero() || !end.After(start) {
		if allDay {
			end = start.AddDate(0, 0, 1)
		} else {
			end = start
		}
	}
	return
}

// recurrence builds the rule set for a recurring component, or nil.
func recurrence(comp *ical.Component, start time.Time) *rrule.Set {
	opt, err := comp.Props.RecurrenceRule()
	if err != nil || opt == nil {
		return nil
	}
	opt.Dtstart = start
	rule, err := rrule.NewRRule(*opt)
	if err != nil {
		return nil
	}
	set := &rrule.Set{}
	set.RRule(rule)
	set.DTStart(start)
	for i := range comp.Props[ical.PropExceptionDates] {
		p := comp.Props[ical.PropExceptionDates][i]
		for _, v := range strings.Split(p.Value, ",") {
			q := p
			q.Value = v
			if t, _, ok := propTime(&q); ok {
				set.ExDate(t)
			}
		}
	}
	for i := range comp.Props[ical.PropRecurrenceDates] {
		if t, _, ok := propTime(&comp.Props[ical.PropRecurrenceDates][i]); ok {
			set.RDate(t)
		}
	}
	return set
}

func eventFrom(comp *ical.Component, href, calendar string, start, end time.Time, allDay bool) Event {
	summary := text(comp, ical.PropSummary)
	if summary == "" {
		summary = "(no title)"
	}
	return Event{
		UID: text(comp, ical.PropUID), Href: href, Calendar: calendar,
		Summary: summary, Location: text(comp, ical.PropLocation),
		Start: formatTime(start, allDay), End: formatTime(end, allDay), AllDay: allDay,
	}
}

// ExpandEvents turns one calendar object into the occurrences that overlap
// [from, to): recurring events are expanded (EXDATE/RDATE respected), and
// overridden occurrences (RECURRENCE-ID) replace the generated ones.
func ExpandEvents(obj Object, calendar string, from, to time.Time) []Event {
	cal, err := parse(obj.Data)
	if err != nil {
		return nil
	}
	var master *ical.Component
	overrides := map[int64]*ical.Component{}
	for _, child := range cal.Children {
		if child.Name != ical.CompEvent {
			continue
		}
		if rid := child.Props.Get(ical.PropRecurrenceID); rid != nil {
			if t, _, ok := propTime(rid); ok {
				overrides[t.Unix()] = child
			}
			continue
		}
		master = child
	}

	var out []Event
	overlaps := func(s, e time.Time) bool {
		return s.Before(to) && e.After(from) || (s.Equal(e) && !s.Before(from) && s.Before(to))
	}

	if master != nil {
		start, end, allDay, ok := span(master)
		if ok {
			dur := end.Sub(start)
			if set := recurrence(master, start); set != nil {
				for _, t := range set.Between(from.Add(-dur), to, true) {
					if _, replaced := overrides[t.Unix()]; replaced {
						continue
					}
					if overlaps(t, t.Add(dur)) {
						out = append(out, eventFrom(master, obj.Href, calendar, t, t.Add(dur), allDay))
					}
				}
			} else if overlaps(start, end) {
				out = append(out, eventFrom(master, obj.Href, calendar, start, end, allDay))
			}
		}
	}
	for _, ov := range overrides {
		if start, end, allDay, ok := span(ov); ok && overlaps(start, end) {
			out = append(out, eventFrom(ov, obj.Href, calendar, start, end, allDay))
		}
	}
	return out
}

// TodoFrom reads the todo in one calendar object.
func TodoFrom(obj Object, calendar string) (Todo, bool) {
	cal, err := parse(obj.Data)
	if err != nil {
		return Todo{}, false
	}
	for _, child := range cal.Children {
		if child.Name != ical.CompToDo || child.Props.Get(ical.PropRecurrenceID) != nil {
			continue
		}
		t := Todo{UID: text(child, ical.PropUID), Href: obj.Href, ETag: obj.ETag, Calendar: calendar,
			Summary: text(child, ical.PropSummary)}
		if t.Summary == "" {
			t.Summary = "(no title)"
		}
		if due, allDay, ok := propTime(child.Props.Get(ical.PropDue)); ok {
			t.Due, t.DueAllDay = formatTime(due, allDay), allDay
		}
		status := strings.ToUpper(text(child, ical.PropStatus))
		t.Completed = status == "COMPLETED" || (child.Props.Get(ical.PropCompleted) != nil && status != "NEEDS-ACTION")
		if p := child.Props.Get(ical.PropPriority); p != nil {
			t.Priority, _ = p.Int()
		}
		return t, true
	}
	return Todo{}, false
}

// SortEvents orders events by start, all-day first on the same day.
func SortEvents(evs []Event) {
	sort.SliceStable(evs, func(i, j int) bool {
		a, b := evs[i].Start, evs[j].Start
		if a[:10] != b[:10] {
			return a < b
		}
		if evs[i].AllDay != evs[j].AllDay {
			return evs[i].AllDay
		}
		return a < b
	})
}

// ---- Writing ----

// NewUID makes a random UID for a new object.
func NewUID() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b) + "@pulsar-shell"
}

func newCalendar(child *ical.Component) *ical.Calendar {
	cal := ical.NewCalendar()
	cal.Props.SetText(ical.PropVersion, "2.0")
	cal.Props.SetText(ical.PropProductID, "-//Pulsar Shell//Calendar//EN")
	cal.Children = append(cal.Children, child)
	return cal
}

func setTime(props ical.Props, name string, t time.Time, allDay bool) {
	if allDay {
		props.SetDate(name, t)
	} else {
		props.SetDateTime(name, t.UTC())
	}
}

// NewEventICS builds a new event. end is exclusive (for all-day: the day after).
func NewEventICS(uid, summary, location string, start, end time.Time, allDay bool) (string, error) {
	ev := ical.NewComponent(ical.CompEvent)
	ev.Props.SetText(ical.PropUID, uid)
	ev.Props.SetDateTime(ical.PropDateTimeStamp, time.Now().UTC())
	ev.Props.SetText(ical.PropSummary, summary)
	if location != "" {
		ev.Props.SetText(ical.PropLocation, location)
	}
	setTime(ev.Props, ical.PropDateTimeStart, start, allDay)
	setTime(ev.Props, ical.PropDateTimeEnd, end, allDay)
	return encode(newCalendar(ev))
}

// NewTodoICS builds a new todo; due may be zero.
func NewTodoICS(uid, summary string, due time.Time, dueAllDay bool) (string, error) {
	td := ical.NewComponent(ical.CompToDo)
	td.Props.SetText(ical.PropUID, uid)
	td.Props.SetDateTime(ical.PropDateTimeStamp, time.Now().UTC())
	td.Props.SetText(ical.PropSummary, summary)
	td.Props.SetText(ical.PropStatus, "NEEDS-ACTION")
	if !due.IsZero() {
		setTime(td.Props, ical.PropDue, due, dueAllDay)
	}
	return encode(newCalendar(td))
}

// SetTodoDone marks the todo in an object done or not done.
func SetTodoDone(data string, done bool) (string, error) {
	cal, err := parse(data)
	if err != nil {
		return "", err
	}
	found := false
	for _, child := range cal.Children {
		if child.Name != ical.CompToDo || child.Props.Get(ical.PropRecurrenceID) != nil {
			continue
		}
		found = true
		if done {
			child.Props.SetText(ical.PropStatus, "COMPLETED")
			child.Props.SetDateTime(ical.PropCompleted, time.Now().UTC())
			pc := ical.NewProp(ical.PropPercentComplete) // INTEGER, not TEXT
			pc.Value = "100"
			child.Props.Set(pc)
		} else {
			child.Props.SetText(ical.PropStatus, "NEEDS-ACTION")
			child.Props.Del(ical.PropCompleted)
			child.Props.Del(ical.PropPercentComplete)
		}
		child.Props.SetDateTime(ical.PropLastModified, time.Now().UTC())
		child.Props.SetDateTime(ical.PropDateTimeStamp, time.Now().UTC())
	}
	if !found {
		return "", fmt.Errorf("no todo in object")
	}
	return encode(cal)
}
