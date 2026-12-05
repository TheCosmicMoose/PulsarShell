// Package caldav is a small CalDAV client for the Pulsar Shell calendar:
// discovery (principal -> calendar home -> calendars), fetching events and
// todos, and writing new objects or updated todos.
package caldav

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// Client talks to one CalDAV server with HTTP basic auth.
type Client struct {
	base *url.URL
	user string
	pass string
	http *http.Client
}

// NewClient parses the server URL ("https://host/dav/" or "host/dav").
func NewClient(server, user, pass string) (*Client, error) {
	server = strings.TrimSpace(server)
	if server == "" {
		return nil, errors.New("server URL is empty")
	}
	if !strings.Contains(server, "://") {
		server = "https://" + server
	}
	u, err := url.Parse(server)
	if err != nil || u.Host == "" {
		return nil, fmt.Errorf("invalid server URL %q", server)
	}
	if !strings.HasSuffix(u.Path, "/") {
		u.Path += "/"
	}
	return &Client{base: u, user: user, pass: pass, http: &http.Client{Timeout: 25 * time.Second}}, nil
}

// HTTPError is a non-success HTTP status from the server.
type HTTPError struct {
	Method, URL string
	Status      int
}

func (e *HTTPError) Error() string {
	switch e.Status {
	case 401:
		return "the server rejected the username or password"
	case 403:
		return "the server refused access (403)"
	case 404:
		return "not found on the server (404): " + e.URL
	}
	return fmt.Sprintf("%s %s: HTTP %d", e.Method, e.URL, e.Status)
}

// IsOffline reports whether err means the server couldn't be reached at all
// (as opposed to the server answering with an error).
func IsOffline(err error) bool {
	var ue *url.Error
	var ne net.Error
	return errors.As(err, &ue) || errors.As(err, &ne)
}

// Resolve turns an href from the server into an absolute URL.
func (c *Client) Resolve(href string) string {
	u, err := c.base.Parse(href)
	if err != nil {
		return href
	}
	return u.String()
}

// Path returns the path part of an href (what calendars are keyed by).
func (c *Client) Path(href string) string {
	u, err := c.base.Parse(href)
	if err != nil {
		return href
	}
	return u.EscapedPath()
}

func (c *Client) do(method, target string, headers map[string]string, body string) (*http.Response, []byte, error) {
	req, err := http.NewRequest(method, c.Resolve(target), strings.NewReader(body))
	if err != nil {
		return nil, nil, err
	}
	req.SetBasicAuth(c.user, c.pass)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 64<<20))
	if err != nil {
		return resp, nil, err
	}
	return resp, data, nil
}

// ---- WebDAV multistatus ----

type hrefProp struct {
	Href string `xml:"DAV: href"`
}

type davProp struct {
	CurrentUserPrincipal hrefProp `xml:"DAV: current-user-principal"`
	CalendarHomeSet      hrefProp `xml:"urn:ietf:params:xml:ns:caldav calendar-home-set"`
	ResourceType         struct {
		Calendar *struct{} `xml:"urn:ietf:params:xml:ns:caldav calendar"`
	} `xml:"DAV: resourcetype"`
	DisplayName string `xml:"DAV: displayname"`
	Color       string `xml:"http://apple.com/ns/ical/ calendar-color"`
	Components  struct {
		Comp []struct {
			Name string `xml:"name,attr"`
		} `xml:"urn:ietf:params:xml:ns:caldav comp"`
	} `xml:"urn:ietf:params:xml:ns:caldav supported-calendar-component-set"`
	ETag         string `xml:"DAV: getetag"`
	CalendarData string `xml:"urn:ietf:params:xml:ns:caldav calendar-data"`
}

type davResponse struct {
	Href      string `xml:"DAV: href"`
	Propstats []struct {
		Status string  `xml:"DAV: status"`
		Prop   davProp `xml:"DAV: prop"`
	} `xml:"DAV: propstat"`
}

// prop merges the propstats that succeeded (200).
func (r davResponse) prop() davProp {
	var out davProp
	for _, ps := range r.Propstats {
		if !strings.Contains(ps.Status, " 200") {
			continue
		}
		p := ps.Prop
		if p.CurrentUserPrincipal.Href != "" {
			out.CurrentUserPrincipal = p.CurrentUserPrincipal
		}
		if p.CalendarHomeSet.Href != "" {
			out.CalendarHomeSet = p.CalendarHomeSet
		}
		if p.ResourceType.Calendar != nil {
			out.ResourceType = p.ResourceType
		}
		if p.DisplayName != "" {
			out.DisplayName = p.DisplayName
		}
		if p.Color != "" {
			out.Color = p.Color
		}
		if len(p.Components.Comp) > 0 {
			out.Components = p.Components
		}
		if p.ETag != "" {
			out.ETag = p.ETag
		}
		if p.CalendarData != "" {
			out.CalendarData = p.CalendarData
		}
	}
	return out
}

func (c *Client) multistatus(method, target, depth, body string) ([]davResponse, error) {
	resp, data, err := c.do(method, target, map[string]string{
		"Depth":        depth,
		"Content-Type": "application/xml; charset=utf-8",
	}, body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != 207 {
		return nil, &HTTPError{method, c.Resolve(target), resp.StatusCode}
	}
	var ms struct {
		Responses []davResponse `xml:"DAV: response"`
	}
	if err := xml.NewDecoder(bytes.NewReader(data)).Decode(&ms); err != nil {
		return nil, fmt.Errorf("reading %s response: %w", method, err)
	}
	return ms.Responses, nil
}

// ---- Discovery ----

// Calendar is a calendar collection on the server.
type Calendar struct {
	Href   string `json:"href"`
	Name   string `json:"name"`
	Color  string `json:"color"`
	Events bool   `json:"events"` // supports VEVENT
	Todos  bool   `json:"todos"`  // supports VTODO
}

const propPrincipal = `<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>`

const propHome = `<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-home-set/></d:prop></d:propfind>`

const propCalendars = `<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:a="http://apple.com/ns/ical/">
  <d:prop><d:resourcetype/><d:displayname/><a:calendar-color/><c:supported-calendar-component-set/></d:prop>
</d:propfind>`

// Discover finds the user's calendars, starting from the configured URL and
// falling back to /.well-known/caldav.
func (c *Client) Discover() ([]Calendar, error) {
	var principal string
	var firstErr error
	for _, target := range []string{c.base.String(), "/.well-known/caldav"} {
		rs, err := c.multistatus("PROPFIND", target, "0", propPrincipal)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			var he *HTTPError
			if errors.As(err, &he) && he.Status == 401 {
				return nil, err
			}
			continue
		}
		for _, r := range rs {
			if p := r.prop().CurrentUserPrincipal.Href; p != "" {
				principal = p
				break
			}
		}
		if principal != "" {
			break
		}
	}
	if principal == "" {
		if firstErr != nil {
			return nil, fmt.Errorf("couldn't find a CalDAV account at that URL: %w", firstErr)
		}
		return nil, errors.New("couldn't find a CalDAV account at that URL")
	}

	rs, err := c.multistatus("PROPFIND", principal, "0", propHome)
	if err != nil {
		return nil, fmt.Errorf("finding the calendar home: %w", err)
	}
	var home string
	for _, r := range rs {
		if h := r.prop().CalendarHomeSet.Href; h != "" {
			home = h
		}
	}
	if home == "" {
		return nil, errors.New("the server didn't say where the calendars are (no calendar-home-set)")
	}

	rs, err = c.multistatus("PROPFIND", home, "1", propCalendars)
	if err != nil {
		return nil, fmt.Errorf("listing calendars: %w", err)
	}
	var cals []Calendar
	for _, r := range rs {
		p := r.prop()
		if p.ResourceType.Calendar == nil {
			continue
		}
		cal := Calendar{Href: c.Path(r.Href), Name: strings.TrimSpace(p.DisplayName), Color: normalizeColor(p.Color)}
		if cal.Name == "" {
			parts := strings.Split(strings.Trim(cal.Href, "/"), "/")
			cal.Name = parts[len(parts)-1]
		}
		if len(p.Components.Comp) == 0 {
			cal.Events, cal.Todos = true, true // not stated: assume both
		}
		for _, comp := range p.Components.Comp {
			switch strings.ToUpper(comp.Name) {
			case "VEVENT":
				cal.Events = true
			case "VTODO":
				cal.Todos = true
			}
		}
		if cal.Events || cal.Todos {
			cals = append(cals, cal)
		}
	}
	if len(cals) == 0 {
		return nil, errors.New("signed in, but no calendars were found")
	}
	return cals, nil
}

// "#RRGGBBAA" (Apple) -> "#RRGGBB"; anything unusual -> "".
func normalizeColor(s string) string {
	s = strings.TrimSpace(s)
	if len(s) == 9 && s[0] == '#' {
		s = s[:7]
	}
	if len(s) != 7 || s[0] != '#' {
		return ""
	}
	return strings.ToLower(s)
}

// ---- Objects ----

// Object is one calendar resource (an .ics file on the server).
type Object struct {
	Href string
	ETag string
	Data string
}

func timeRange(start, end time.Time) string {
	const f = "20060102T150405Z"
	return fmt.Sprintf(`<c:time-range start="%s" end="%s"/>`, start.UTC().Format(f), end.UTC().Format(f))
}

func (c *Client) query(calendar, component, filter string) ([]Object, error) {
	body := `<?xml version="1.0" encoding="utf-8"?>
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><d:getetag/><c:calendar-data/></d:prop>
  <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="` + component + `">` + filter + `</c:comp-filter></c:comp-filter></c:filter>
</c:calendar-query>`
	rs, err := c.multistatus("REPORT", calendar, "1", body)
	if err != nil {
		return nil, err
	}
	var out []Object
	for _, r := range rs {
		p := r.prop()
		if p.CalendarData == "" {
			continue
		}
		out = append(out, Object{Href: c.Path(r.Href), ETag: p.ETag, Data: p.CalendarData})
	}
	return out, nil
}

// Events returns the event objects that overlap [start, end).
func (c *Client) Events(calendar string, start, end time.Time) ([]Object, error) {
	return c.query(calendar, "VEVENT", timeRange(start, end))
}

// Todos returns every todo object in a calendar.
func (c *Client) Todos(calendar string) ([]Object, error) {
	return c.query(calendar, "VTODO", "")
}

// Get fetches one object.
func (c *Client) Get(href string) (Object, error) {
	resp, data, err := c.do("GET", href, nil, "")
	if err != nil {
		return Object{}, err
	}
	if resp.StatusCode != 200 {
		return Object{}, &HTTPError{"GET", c.Resolve(href), resp.StatusCode}
	}
	return Object{Href: href, ETag: resp.Header.Get("ETag"), Data: string(data)}, nil
}

// ErrConflict means the object changed on the server since we read it.
var ErrConflict = errors.New("changed on the server")

// Put writes an object. With etag "" it must not exist yet; otherwise it
// must still have that etag. Returns the new etag, if the server sent one.
func (c *Client) Put(href, data, etag string) (string, error) {
	headers := map[string]string{"Content-Type": "text/calendar; charset=utf-8"}
	if etag == "" {
		headers["If-None-Match"] = "*"
	} else {
		headers["If-Match"] = etag
	}
	resp, _, err := c.do("PUT", href, headers, data)
	if err != nil {
		return "", err
	}
	switch resp.StatusCode {
	case 200, 201, 204:
		return resp.Header.Get("ETag"), nil
	case 412:
		return "", ErrConflict
	}
	return "", &HTTPError{"PUT", c.Resolve(href), resp.StatusCode}
}
