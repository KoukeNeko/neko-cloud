package main

import (
	"context"
	"os"
	"testing"
)

func TestQQLive(t *testing.T) {
	if os.Getenv("NEKO_LYRICS_LIVE") != "1" {
		t.Skip("set NEKO_LYRICS_LIVE=1 to query QQ Music")
	}
	found, err := fetchQQ(context.Background(), lyricQuery{Title: "藍二乗", Artist: "ヨルシカ", DurationMs: 248000})
	if err != nil {
		t.Fatal(err)
	}
	d := found[0]
	if !d.Words || len(d.Lines) < 10 {
		t.Fatalf("want word-synced lyrics, got words=%v lines=%d", d.Words, len(d.Lines))
	}
	if d.Lines[0].Roma == "" {
		t.Fatalf("no romanization: %+v", d.Lines[0])
	}
	t.Logf("lines=%d first=%q / %q", len(d.Lines), d.Lines[0].Text, d.Lines[0].Roma)
}
