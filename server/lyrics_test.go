package main

import (
	"bytes"
	"compress/zlib"
	"encoding/base64"
	"encoding/hex"
	"math"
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

func TestParseTTML(t *testing.T) {
	// Apple Music style: word spans with spaces between them, background vocals, a duet partner, and
	// translation and transliteration in the head keyed by itunes:key.
	ttml := `<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
<head><metadata><ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>
<iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
<translations><translation lang="zh-Hant"><text for="L1">你好世界</text></translation></translations>
<transliterations><transliteration lang="ja-Latn"><text for="L2">ai</text></transliteration></transliterations>
</iTunesMetadata></metadata></head>
<body><div begin="1.0" end="9.0">
<p begin="1.000" end="3.000" ttm:agent="v1" itunes:key="L1"><span begin="1.000" end="1.500">Hello</span> <span begin="1.500" end="2.200">world</span><span ttm:role="x-bg"><span begin="2.200" end="3.000">(yeah)</span></span></p>
<p begin="00:04.000" end="00:05.500" ttm:agent="v2" itunes:key="L2"><span begin="00:04.000" end="00:05.500">愛</span></p>
<p begin="6s" end="7s" ttm:agent="v1000">Everyone sings</p>
</div></body></tt>`
	d := parseLocal(ttml)
	if !d.Words || len(d.Lines) != 3 {
		t.Fatalf("doc: %+v", d)
	}
	l := d.Lines[0]
	if l.Text != "Hello world" || l.Tr != "你好世界" || l.Duet || len(l.Words) != 3 || l.Words[0].Text != "Hello " || !l.Words[2].Bg || math.Abs(l.Words[1].D-0.7) > 1e-9 {
		t.Fatalf("line 1: %+v", l)
	}
	if l := d.Lines[1]; !l.Duet || l.Roma != "ai" || l.T != 4 || l.Words[0].D != 1.5 {
		t.Fatalf("duet line: %+v", l)
	}
	if l := d.Lines[2]; l.Duet || l.Text != "Everyone sings" || l.T != 6 || len(l.Words) != 0 {
		t.Fatalf("group line: %+v", l)
	}
	if d.text() != "[00:01.00]Hello world\n[00:04.00]愛\n[00:06.00]Everyone sings\n" {
		t.Fatalf("lrc for old clients: %q", d.text())
	}
}

func TestToTraditional(t *testing.T) {
	if got := toTraditional("这样的人生 为什么 Hello"); got != "這樣的人生 為什麼 Hello" {
		t.Fatalf("got %q", got)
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

func TestQRC(t *testing.T) {
	qrc := "<?xml version=\"1.0\"?><QrcInfos><LyricInfo><Lyric_1 LyricType=\"1\" LyricContent=\"[ti:Song]\n[0,900]Song - Moss(0,900)\n[1000,800]hel(1000,300)lo(1300,500)\n[2000,500]a &amp; b(2000,500)\n\"/></LyricInfo></QrcInfos>"
	var z bytes.Buffer
	w := zlib.NewWriter(&z)
	w.Write([]byte(qrc))
	w.Close()
	for z.Len()%8 != 0 {
		z.WriteByte(0)
	}
	key := []byte("!@#)(*$%123ZXC!@!@#)(NHL")
	enc := [3]qqKeys{qqKeySchedule(key[0:], false), qqKeySchedule(key[8:], true), qqKeySchedule(key[16:], false)}
	var out []byte
	for b := z.Bytes(); len(b) > 0; b = b[8:] {
		blk := b[:8]
		for k := range enc {
			r := qqCrypt(blk, &enc[k])
			blk = r[:]
		}
		out = append(out, blk...)
	}
	text, err := decodeQRC(hex.EncodeToString(out))
	if err != nil || text != qrc {
		t.Fatalf("round trip: %q %v", text, err)
	}
	d := parseQRC(text)
	if !d.Words || len(d.Lines) != 2 || d.Lines[0].Text != "hello" || d.Lines[0].Words[1].T != 1.3 || d.Lines[1].Text != "a & b" {
		t.Fatalf("parse: %+v", d.Lines)
	}
}
