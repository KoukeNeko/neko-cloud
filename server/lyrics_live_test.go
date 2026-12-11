package main

import (
	"context"
	"os"
	"strings"
	"testing"
)

// TestLyricsLive asks the real providers; run with NEKO_LYRICS_LIVE=1 to check they still answer.
func TestLyricsLive(t *testing.T) {
	if os.Getenv("NEKO_LYRICS_LIVE") == "" {
		t.Skip("set NEKO_LYRICS_LIVE=1 to query the lyric sites")
	}
	q := lyricQuery{Title: "藍二乗", Artist: "ヨルシカ", Album: "だから僕は音楽を辞めた", DurationMs: 246000}
	for _, p := range lyricProviders {
		takes, err := p.fetch(context.Background(), q)
		if len(takes) == 0 {
			t.Errorf("%s found nothing: %v", p.name, err)
			continue
		}
		d := takes[0]
		t.Logf("%s: rank %d, %d lines, %d takes, err %v", p.name, d.rank(), len(d.Lines), len(takes), err)
		if len(d.Lines) > 2 {
			t.Logf("  %+v", d.Lines[2])
		}
		if d.rank() < 2 {
			t.Errorf("%s found no synced lyrics", p.name)
		}
	}
	docs, _ := fetchOnline(context.Background(), q)
	options := distinctLyricOptions(docs, q.DurationMs)
	if len(options) == 0 {
		t.Fatal("no lyrics matched")
	}
	d := options[0]
	if d.Source != "kugou" || !d.Words {
		t.Fatalf("best: %s words=%v", d.Source, d.Words)
	}
	tr := ""
	for _, l := range d.Lines {
		tr += l.Tr
	}
	t.Logf("translation sample: %.60s", tr)
	if tr == "" || strings.ContainsAny(tr, "这为样响着纸") {
		t.Fatal("translation missing or still in Simplified Chinese")
	}
}
