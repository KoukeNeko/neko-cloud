package main

import (
	"context"
	"os"
	"testing"
)

// TestLyricsLive asks the real providers; run with NEKO_LYRICS_LIVE=1 to check they still answer.
func TestLyricsLive(t *testing.T) {
	if os.Getenv("NEKO_LYRICS_LIVE") == "" {
		t.Skip("set NEKO_LYRICS_LIVE=1 to query KuGou, NetEase and LRCLIB")
	}
	q := lyricQuery{Title: "藍二乗", Artist: "ヨルシカ", Album: "だから僕は音楽を辞めた", DurationMs: 246000}
	for _, p := range lyricProviders {
		d, err := p.fetch(context.Background(), q)
		t.Logf("%s: rank %d, %d lines, err %v", p.name, d.rank(), len(d.Lines), err)
		if len(d.Lines) > 2 {
			t.Logf("  %+v", d.Lines[2])
		}
		if d.rank() < 2 {
			t.Errorf("%s found no synced lyrics", p.name)
		}
	}
	if d, _ := fetchOnline(context.Background(), q); d.Source != "kugou" || !d.Words {
		t.Fatalf("best: %s words=%v", d.Source, d.Words)
	}
}
