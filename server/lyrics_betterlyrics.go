package main

import (
	"context"
	"math"
	"net/url"
	"strconv"
	"strings"
)

// The two open TTML sources Better Lyrics reads: its own API (Apple Music's word timing) and
// BiniLyrics' lrc.red. Both answer word-timed TTML, which parseTTML reads.

var (
	betterLyricsURL = "https://lyrics-api.boidu.dev/getLyrics"
	biniLyricsURL   = "https://lrc.red"
)

func fetchBetterLyrics(ctx context.Context, q lyricQuery) (lyricsDoc, error) {
	v := url.Values{"s": {q.Title}, "a": {q.Artist}}
	if q.DurationMs > 0 {
		v.Set("d", strconv.Itoa(int(math.Round(float64(q.DurationMs)/1000))))
	}
	var r struct {
		TTML string `json:"ttml"`
	}
	// The API matches on what we sent. Without a key it serves only songs it already has and turns
	// the rest away with a 401, which is a miss, not an outage to retry.
	err := getJSON(ctx, betterLyricsURL+"?"+v.Encode(), &r)
	if err != nil && strings.HasSuffix(err.Error(), ": 401 Unauthorized") {
		return lyricsDoc{}, errNoLyrics
	}
	if err != nil {
		return lyricsDoc{}, err
	}
	d := parseTTML(r.TTML)
	if d.rank() == 0 {
		return lyricsDoc{}, errNoLyrics
	}
	d.Source = "betterlyrics"
	return d, nil
}

func fetchBiniLyrics(ctx context.Context, q lyricQuery) (lyricsDoc, error) {
	var found struct {
		Hits []struct {
			ISRC     string  `json:"isrc"`
			Title    string  `json:"title"`
			Duration float64 `json:"duration"`
		} `json:"hits"`
	}
	if err := getJSON(ctx, biniLyricsURL+"/search.json?"+url.Values{"q": {q.Title}}.Encode(), &found); err != nil {
		return lyricsDoc{}, err
	}
	// Its artists are often romanized (Yorushika for ヨルシカ), so a hit is judged by title and length.
	byTitle := lyricQuery{Title: q.Title, DurationMs: q.DurationMs}
	for _, h := range found.Hits {
		if h.ISRC == "" || !byTitle.matches(h.Title, "", int(h.Duration*1000)) {
			continue
		}
		text, err := getText(ctx, biniLyricsURL+"/s/"+url.PathEscape(h.ISRC)+".ttml")
		if err != nil {
			return lyricsDoc{}, err
		}
		d := parseTTML(text)
		if d.rank() == 0 {
			continue
		}
		d.Source = "binilyrics"
		d.Duration = h.Duration
		// It tags every song "en", which would hide Japanese readings; let the text decide.
		d.Language = ""
		return d, nil
	}
	return lyricsDoc{}, errNoLyrics
}
