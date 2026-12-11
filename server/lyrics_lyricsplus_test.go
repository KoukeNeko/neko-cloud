package main

import (
	"encoding/json"
	"testing"
)

func TestLyricsPlus(t *testing.T) {
	var r lyricsPlusReply
	body := `{"type":"Word","metadata":{"totalDuration":"3:21.570","language":"en"},"lyrics":[
		{"time":1000,"duration":2000,"text":"Hello there (there)","syllabus":[
			{"time":1000,"duration":500,"text":"Hel"},{"time":1500,"duration":500,"text":"lo "},
			{"time":2000,"duration":400,"text":"there "},{"time":2400,"duration":600,"text":"(there)","isBackground":true}],
			"element":{"singer":"v1"}},
		{"time":4000,"duration":1000,"text":"Answer","syllabus":[{"time":4000,"duration":1000,"text":"Answer"}],"element":{"singer":"v2"}},
		{"time":6000,"duration":1000,"text":"Together","syllabus":[{"time":6000,"duration":1000,"text":"Together"}],"element":{"singer":"v1000"}}]}`
	if err := json.Unmarshal([]byte(body), &r); err != nil {
		t.Fatal(err)
	}
	if got := r.durationMs(); got != 201570 {
		t.Fatalf("duration %d", got)
	}
	d := r.doc()
	if d.Source != "lyricsplus" || !d.Words || d.rank() != 3 || len(d.Lines) != 3 {
		t.Fatalf("doc %+v", d)
	}
	l := d.Lines[0]
	// Background vocals keep their timing but stay out of the line's text.
	if l.Text != "Hello there" || len(l.Words) != 4 || !l.Words[3].Bg || l.T != 1 || l.End != 3 {
		t.Fatalf("line %+v", l)
	}
	if l.Duet || !d.Lines[1].Duet || d.Lines[2].Duet {
		t.Fatal("duet sides")
	}
	if (lyricsPlusReply{Type: "None"}).doc().rank() != 0 {
		t.Fatal("an empty reply counted")
	}
}

func TestNewProviderIsAskedOnce(t *testing.T) {
	before := cachedLyrics{Asked: []string{"kugou", "qq", "netease", "lrclib"}}
	if before.askedAll() {
		t.Fatal("a row from before LyricsPlus counted as asked")
	}
	if !(cachedLyrics{Asked: providerNames(), Takes: true}).askedAll() {
		t.Fatal("a fresh row counted as stale")
	}
	if (cachedLyrics{Asked: providerNames()}).askedAll() {
		t.Fatal("a row from before every take was kept counted as asked")
	}
}
