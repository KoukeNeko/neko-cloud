package main

import (
	"context"
	"math"
	"net/url"
	"strconv"
	"strings"
)

// LyricsPlus (lyricsplus.binimum.org, the open KPoe API that BiniLyrics serves) returns Apple Music's
// word-timed lyrics as JSON: a line per entry, its words in "syllabus", times in milliseconds.

var lyricsPlusURL = "https://lyricsplus.binimum.org/v2/lyrics/get"

type lyricsPlusReply struct {
	Type     string `json:"type"` // Word, Line or None
	Metadata struct {
		TotalDuration string `json:"totalDuration"` // "4:15.884"
		Language      string `json:"language"`
	} `json:"metadata"`
	Lyrics []struct {
		Time     float64 `json:"time"`
		Duration float64 `json:"duration"`
		Text     string  `json:"text"`
		Syllabus []struct {
			Time         float64 `json:"time"`
			Duration     float64 `json:"duration"`
			Text         string  `json:"text"`
			IsBackground bool    `json:"isBackground"`
		} `json:"syllabus"`
		Element struct {
			Singer string `json:"singer"`
		} `json:"element"`
	} `json:"lyrics"`
}

// durationMs reads "m:ss.fff"; 0 when it is missing or malformed.
func (r lyricsPlusReply) durationMs() int {
	m, s, ok := strings.Cut(r.Metadata.TotalDuration, ":")
	mins, err1 := strconv.Atoi(m)
	secs, err2 := strconv.ParseFloat(s, 64)
	if !ok || err1 != nil || err2 != nil {
		return 0
	}
	return int(math.Round((float64(mins)*60 + secs) * 1000))
}

func (r lyricsPlusReply) doc() lyricsDoc {
	if r.Type != "Word" && r.Type != "Line" {
		return lyricsDoc{}
	}
	var lines []lyricLine
	mainSinger := ""
	for _, e := range r.Lyrics {
		l := lyricLine{T: e.Time / 1000, End: (e.Time + e.Duration) / 1000, Text: e.Text}
		// As in TTML: the first singer is on the left, a second one (not the "v1000" group) answers.
		if s := e.Element.Singer; s != "" {
			if mainSinger == "" {
				mainSinger = s
			}
			l.Duet = s != mainSinger && s != "v1000"
		}
		if r.Type == "Word" && len(e.Syllabus) > 0 {
			l.Text = ""
			for _, s := range e.Syllabus {
				l.Words = append(l.Words, lyricWord{T: s.Time / 1000, D: s.Duration / 1000, Text: s.Text, Bg: s.IsBackground})
				if !s.IsBackground {
					l.Text += s.Text
				}
			}
		}
		l.Text = strings.Join(strings.Fields(l.Text), " ")
		lines = append(lines, l)
	}
	return finishLines(lyricsDoc{Source: "lyricsplus", Synced: true, Language: r.Metadata.Language}, lines)
}

func fetchLyricsPlus(ctx context.Context, q lyricQuery) (lyricsDoc, error) {
	v := url.Values{"title": {q.Title}, "artist": {q.Artist}}
	if q.Album != "" {
		v.Set("album", q.Album)
	}
	if q.DurationMs > 0 {
		v.Set("duration", strconv.Itoa(int(math.Round(float64(q.DurationMs)/1000))))
	}
	var r lyricsPlusReply
	if err := getJSON(ctx, lyricsPlusURL+"?"+v.Encode(), &r); err != nil {
		return lyricsDoc{}, err
	}
	// The API matches on what we sent, then reports names in its own (often English) form, or none
	// when it fell back to another site; so only its length is checked, as matches does.
	if d := r.durationMs(); q.DurationMs > 5000 && d > 5000 && abs(q.DurationMs-d) > 3000 {
		return lyricsDoc{}, errNoLyrics
	}
	if d := r.doc(); d.rank() > 0 {
		d.Duration = float64(r.durationMs()) / 1000
		return d, nil
	}
	return lyricsDoc{}, errNoLyrics
}
