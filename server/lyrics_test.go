package main

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"testing"
)

// encodeKRC is decodeKRC backwards, for fake KuGou answers.
func encodeKRC(text string) string {
	var z bytes.Buffer
	w := zlib.NewWriter(&z)
	w.Write([]byte(text))
	w.Close()
	b := z.Bytes()
	for i := range b {
		b[i] ^= krcKey[i%len(krcKey)]
	}
	return base64.StdEncoding.EncodeToString(append([]byte("krc1"), b...))
}

func TestParseLRC(t *testing.T) {
	d := parseLRC(string(rune(0xFEFF)) + "[ti:x]\n[00:00.00]作词 : n-buna\n[00:01.50][01:02]a\n[00:01.50]甲\n[00:03.00]<00:03.00>Hel<00:03.40>lo <00:04.00>you<00:04.50>\n[00:05.00]")
	if !d.Synced || !d.Words || len(d.Lines) != 4 || d.Lines[2].Text != "" { // the gap at 5s stays
		t.Fatalf("doc: %+v", d)
	}
	if l := d.Lines[0]; l.T != 1.5 || l.Text != "a" || l.Tr != "甲" || l.End != 3 {
		t.Fatalf("translated line: %+v", l) // the credit line is gone; the same-time line is the translation
	}
	w := d.Lines[1].Words
	if d.Lines[1].Text != "Hello you" || len(w) != 3 || w[0].D < 0.39 || w[0].D > 0.41 || w[2].T != 4 || w[2].D != 0.5 || d.Lines[1].End != 4.5 {
		t.Fatalf("words: %+v", d.Lines[1])
	}
	if d.Lines[3].T != 62 {
		t.Fatalf("repeated stamp: %+v", d.Lines[3])
	}
	if p := parseLRC("just\nwords"); p.Synced || p.Plain != "just\nwords" || p.rank() != 1 {
		t.Fatalf("plain: %+v", p)
	}
	if got := (lyricsDoc{Synced: true, Lines: []lyricLine{{T: 61.25, Text: "x"}}}).text(); got != "[01:01.25]x\n" {
		t.Fatalf("lrc out: %q", got)
	}
}

func TestParseKRC(t *testing.T) {
	// language holds romaji (type 0) and translation (type 1), one entry per line including the title line.
	lang := base64.StdEncoding.EncodeToString([]byte(`{"content":[{"type":0,"lyricContent":[["t"],["a ","i"]]},{"type":1,"lyricContent":[["t"],["藍色"]]}]}`))
	text := "[ti:藍]\n[language:" + lang + "]\n[0,300]<0,100,0>藍 - <100,200,0>ヨルシカ\n[1000,800]<0,300,0>あ<300,500,0>い\n"
	got, err := decodeKRC(encodeKRC(text))
	if err != nil || got != text {
		t.Fatalf("krc round trip: %v %q", err, got)
	}
	d := parseKRC(got)
	if !d.Words || len(d.Lines) != 1 {
		t.Fatalf("doc: %+v", d)
	}
	l := d.Lines[0]
	if l.Text != "あい" || l.T != 1 || l.End != 1.8 || l.Tr != "藍色" || l.Roma != "a i" || l.Words[1].T != 1.3 || l.Words[1].D != 0.5 {
		t.Fatalf("line: %+v", l)
	}
	if _, err := decodeKRC(base64.StdEncoding.EncodeToString([]byte("nope"))); err == nil {
		t.Fatal("bad header accepted")
	}
}

func TestLyricMatching(t *testing.T) {
	q := lyricQuery{Title: "藍二乗", Artist: "ヨルシカ", DurationMs: 246000}
	if !q.matches("藍二乗", "ヨルシカ (Yorushika)", 245968) {
		t.Fatal("same song with a romanized artist note")
	}
	if q.matches("藍二乗", "ヨルシカ", 241867) {
		t.Fatal("a live take four seconds shorter matched")
	}
	if q.matches("ただ君に晴れ", "ヨルシカ", 246000) || q.matches("藍二乗", "YOASOBI", 246000) {
		t.Fatal("different title or artist matched")
	}
	if !namesMatch("Ｈｅｌｌｏ (Remastered 2011)", "hello") || !namesMatch("Song - Live", "song") || !namesMatch("A feat. B", "a") {
		t.Fatal("normalization")
	}
}
