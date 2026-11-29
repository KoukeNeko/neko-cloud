package main

import (
	"encoding/xml"
	"io"
	"strconv"
	"strings"
)

// TTML is how Apple Music (and Better Lyrics' Apple-sourced lyrics) time words: <p> per line,
// <span begin end> per word, ttm:role="x-bg" for background vocals, ttm:agent for who sings, and
// translations either inline (x-translation) or in the head keyed by itunes:key.

type ttmlNode struct {
	name  string // local name; "" for text
	attrs map[string]string
	text  string
	kids  []*ttmlNode
}

// readTTML parses XML into a tree that keeps text and elements in order (encoding/xml's struct
// decoding would lose the spaces between word spans).
func readTTML(text string) (*ttmlNode, error) {
	d := xml.NewDecoder(strings.NewReader(text))
	d.Strict = false
	root := &ttmlNode{name: "#root"}
	stack := []*ttmlNode{root}
	for {
		tok, err := d.Token()
		if err == io.EOF {
			return root, nil
		}
		if err != nil {
			return nil, err
		}
		top := stack[len(stack)-1]
		switch t := tok.(type) {
		case xml.StartElement:
			n := &ttmlNode{name: t.Name.Local, attrs: map[string]string{}}
			for _, a := range t.Attr {
				n.attrs[a.Name.Local] = a.Value
			}
			top.kids = append(top.kids, n)
			stack = append(stack, n)
		case xml.EndElement:
			if len(stack) > 1 {
				stack = stack[:len(stack)-1]
			}
		case xml.CharData:
			top.kids = append(top.kids, &ttmlNode{text: string(t)})
		}
	}
}

func (n *ttmlNode) find(name string, visit func(*ttmlNode)) {
	for _, k := range n.kids {
		if k.name == name {
			visit(k)
		}
		k.find(name, visit)
	}
}

func (n *ttmlNode) allText() string {
	if n.name == "" {
		return n.text
	}
	var b strings.Builder
	for _, k := range n.kids {
		b.WriteString(k.allText())
	}
	return b.String()
}

// ttmlTime reads "12.5", "12.5s", "01:02.5" or "1:01:02.5" as seconds; ok false when empty or bad.
func ttmlTime(s string) (float64, bool) {
	s = strings.TrimSuffix(strings.TrimSpace(s), "s")
	if s == "" {
		return 0, false
	}
	t := 0.0
	for _, part := range strings.Split(s, ":") {
		f, err := strconv.ParseFloat(part, 64)
		if err != nil {
			return 0, false
		}
		t = t*60 + f
	}
	return t, true
}

func parseTTML(text string) lyricsDoc {
	root, err := readTTML(text)
	if err != nil {
		return lyricsDoc{}
	}
	// Head translations and transliterations: <text for="L1">, keyed by the line's itunes:key.
	tr, roma := map[string]string{}, map[string]string{}
	root.find("translation", func(n *ttmlNode) {
		n.find("text", func(t *ttmlNode) { tr[t.attrs["for"]] = strings.TrimSpace(t.allText()) })
	})
	root.find("transliteration", func(n *ttmlNode) {
		n.find("text", func(t *ttmlNode) { roma[t.attrs["for"]] = strings.TrimSpace(t.allText()) })
	})
	var lines []lyricLine
	mainAgent := ""
	root.find("p", func(p *ttmlNode) {
		begin, ok := ttmlTime(p.attrs["begin"])
		if !ok {
			return
		}
		end, _ := ttmlTime(p.attrs["end"])
		l := lyricLine{T: begin, End: end, Tr: tr[p.attrs["key"]], Roma: roma[p.attrs["key"]]}
		// The first singer is on the left; a second one (not the "v1000" group) answers on the right.
		if a := p.attrs["agent"]; a != "" {
			if mainAgent == "" {
				mainAgent = a
			}
			l.Duet = a != mainAgent && a != "v1000"
		}
		var walk func(n *ttmlNode, bg bool)
		walk = func(n *ttmlNode, bg bool) {
			for _, k := range n.kids {
				switch {
				case k.name == "":
					// Spaces between spans belong to the word before them.
					if w := len(l.Words); w > 0 {
						l.Words[w-1].Text += k.text
					} else if strings.TrimSpace(k.text) != "" {
						l.Text += k.text
					}
				case k.attrs["role"] == "x-translation":
					l.Tr = strings.TrimSpace(k.allText())
				case k.attrs["role"] == "x-roman":
					l.Roma = strings.TrimSpace(k.allText())
				case k.attrs["role"] == "x-bg":
					walk(k, true)
				default:
					wb, ok1 := ttmlTime(k.attrs["begin"])
					we, ok2 := ttmlTime(k.attrs["end"])
					if ok1 && ok2 && len(k.kids) > 0 && k.kids[0].name == "" {
						l.Words = append(l.Words, lyricWord{T: wb, D: we - wb, Text: k.allText(), Bg: bg})
					} else {
						walk(k, bg)
					}
				}
			}
		}
		walk(p, false)
		if len(l.Words) > 0 {
			l.Text = ""
			for _, w := range l.Words {
				if !w.Bg {
					l.Text += w.Text
				}
			}
		}
		l.Text = strings.Join(strings.Fields(l.Text), " ")
		lines = append(lines, l)
	})
	if len(lines) == 0 {
		return lyricsDoc{}
	}
	doc := lyricsDoc{Source: "local", Synced: true}
	for _, child := range root.kids {
		if child.name == "tt" {
			doc.Language = child.attrs["lang"]
			break
		}
	}
	return finishLines(doc, lines)
}

// parseLocal reads lyrics stored with a song: TTML or LRC (plain text when unstamped).
func parseLocal(text string) lyricsDoc {
	if strings.TrimSpace(text) == "" {
		return lyricsDoc{}
	}
	if t := strings.TrimSpace(strings.TrimPrefix(text, string(rune(0xFEFF)))); strings.HasPrefix(t, "<") && strings.Contains(t, "<tt") {
		return parseTTML(text)
	}
	return parseLRC(text)
}
