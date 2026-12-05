// Package luciole renders the luciole file manager's colors.toml from a theme.
//
// Luciole uses Material-style color roles (primary, primary_container,
// surface_container_high, ...). They're mapped from the theme's palette:
// highlight colors for the accents, accent colors for their "containers",
// and the three background shades (plus blends between them) for surfaces.
// Each on_ color is whichever of the theme's text or background color reads
// better on it. Luciole reloads the file as soon as it changes.
package luciole

import (
	"bytes"
	_ "embed"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"text/template"

	theme "pulsar_shell/internal/theme/thememgr"
)

//go:embed colors.toml.tmpl
var tmplText string

var tmpl = template.Must(template.New("luciole").Parse(tmplText))

type entry struct{ Key, Value string }

type table struct{ Name, Comment string }

type data struct {
	ThemeName string
	Tables    []table
	Groups    [][]entry // blank line between groups, as in luciole's example
}

// Path returns where luciole reads its palette.
func Path() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", fmt.Errorf("finding config directory: %w", err)
	}
	return filepath.Join(dir, "luciole", "colors.toml"), nil
}

// Render turns a validated theme into the contents of colors.toml.
func Render(t *theme.Theme) ([]byte, error) {
	c := t.Colors
	// Text for a background: the theme's light text, or its dark background
	// color when that contrasts more (bright accents).
	on := func(bg string) string {
		if contrast(c.TextPrimary, bg) >= contrast(c.BgPrimary, bg) {
			return c.TextPrimary
		}
		return c.BgPrimary
	}
	accent := func(name, color, container string) []entry {
		return []entry{
			{name, color},
			{"on_" + name, on(color)},
			{name + "_container", container},
			{"on_" + name + "_container", on(container)},
		}
	}

	d := data{
		ThemeName: t.Name,
		Tables: []table{
			{"colors", "Automatic"},
			{"dark", "Dark"},
			{"light", "Light (PulsarShell themes are dark, so this is the same palette)"},
		},
		Groups: [][]entry{
			accent("primary", c.HighlightBlue, c.AccentBlue),
			accent("secondary", c.HighlightAqua, c.AccentAqua),
			accent("tertiary", c.HighlightPurple, c.AccentPurple),
			accent("error", c.HighlightRed, c.AccentRed),
			{
				{"surface", c.BgPrimary},
				{"surface_container_low", mix(c.BgPrimary, c.BgSecondary, 0.5)},
				{"surface_container", c.BgSecondary},
				{"surface_container_high", mix(c.BgSecondary, c.BgModule, 0.5)},
				{"surface_container_highest", c.BgModule},
				{"on_surface", c.TextPrimary},
				{"on_surface_variant", c.TextSecondary},
			},
			{
				{"outline_variant", mix(c.BgModule, c.AccentGray, 0.5)},
				// Hover is HighlightBlue everywhere else in the shell.
				{"hover", c.HighlightBlue},
				{"on_hover", on(c.HighlightBlue)},
				{"shadow", "#000000"},
				{"scrim", "#000000"},
			},
		},
	}

	var buf bytes.Buffer
	if err := tmpl.Execute(&buf, d); err != nil {
		return nil, fmt.Errorf("rendering luciole colors.toml: %w", err)
	}
	return buf.Bytes(), nil
}

// rgb parses "#rrggbb" (validated by the theme already; alpha is ignored).
func rgb(hex string) [3]float64 {
	h := strings.TrimPrefix(hex, "#")
	var out [3]float64
	for i := 0; i < 3 && len(h) >= 2*i+2; i++ {
		v, _ := strconv.ParseUint(h[2*i:2*i+2], 16, 8)
		out[i] = float64(v)
	}
	return out
}

// mix blends a toward b by f (0 = a, 1 = b).
func mix(a, b string, f float64) string {
	x, y := rgb(a), rgb(b)
	var s strings.Builder
	s.WriteByte('#')
	for i := range x {
		fmt.Fprintf(&s, "%02x", int(math.Round(x[i]+(y[i]-x[i])*f)))
	}
	return s.String()
}

// contrast is the WCAG contrast ratio between two colors.
func contrast(a, b string) float64 {
	la, lb := luminance(a), luminance(b)
	if la < lb {
		la, lb = lb, la
	}
	return (la + 0.05) / (lb + 0.05)
}

func luminance(hex string) float64 {
	c := rgb(hex)
	var l [3]float64
	for i, v := range c {
		v /= 255
		if v <= 0.03928 {
			l[i] = v / 12.92
		} else {
			l[i] = math.Pow((v+0.055)/1.055, 2.4)
		}
	}
	return 0.2126*l[0] + 0.7152*l[1] + 0.0722*l[2]
}
