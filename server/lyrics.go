package main

import (
	"bytes"
	"compress/zlib"
	"context"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"reflect"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// Lyrics the way Better Lyrics finds them: the song's own .lrc or tags first, then KuGou (word by
// word, with translation and romaji), NetEase (lines, translation, romaji) and LRCLIB (lines), asked
// in parallel. A result counts only when its title, artist and length match the song; the best kind
// (word-synced > line-synced > plain) wins, the song's own lyrics on a tie.

type lyricWord struct {
	T    float64 `json:"t"` // seconds from the start of the song
	D    float64 `json:"d"`
	Text string  `json:"text"`
	Bg   bool    `json:"bg,omitempty"` // background vocals
}

// lyricRuby is a piece of a line's text; Kana is set on kanji pieces and is their katakana reading.
type lyricRuby struct {
	Text string `json:"text"`
	Kana string `json:"kana,omitempty"`
}

type lyricLine struct {
	T     float64     `json:"t"`
	End   float64     `json:"end,omitempty"`
	Text  string      `json:"text"`
	Words []lyricWord `json:"words,omitempty"`
	Tr    string      `json:"tr,omitempty"`   // translation
	Roma  string      `json:"roma,omitempty"` // romanization
	Kana  string      `json:"kana,omitempty"` // optional Japanese katakana reading
	Ruby  []lyricRuby `json:"ruby,omitempty"` // the line cut so each kanji run carries its own reading
	Duet  bool        `json:"duet,omitempty"` // sung by the second singer of a duet
}

type lyricsDoc struct {
	Source   string      `json:"source"` // local or a lyricProviders name; "" when nothing matched
	Lines    []lyricLine `json:"lines,omitempty"`
	Plain    string      `json:"plain,omitempty"`
	Synced   bool        `json:"synced"`
	Words    bool        `json:"words"`
	Language string      `json:"-"` // explicit language when the source supplies one
	// The length of the recording the lyrics were timed to, in seconds (0 when the source doesn't
	// say), and its album: a take of another length is another recording, such as a live one.
	Duration float64 `json:"duration,omitempty"`
	Album    string  `json:"album,omitempty"`
}

// fits says the lyrics are timed to a recording durationMs long, or don't say what they're timed to.
func (d lyricsDoc) fits(durationMs int) bool {
	return sameLength(int(math.Round(d.Duration*1000)), durationMs)
}

// rank orders kinds of lyrics: 3 word-synced, 2 line-synced, 1 plain, 0 none.
func (d lyricsDoc) rank() int {
	switch {
	case d.Words:
		return 3
	case d.Synced:
		return 2
	case strings.TrimSpace(d.Plain) != "":
		return 1
	}
	return 0
}

// text is the lyrics as LRC (or plain text) for clients that predate lines.
func (d lyricsDoc) text() string {
	if !d.Synced {
		return d.Plain
	}
	var b strings.Builder
	for _, l := range d.Lines {
		ms := int(math.Round(l.T * 1000))
		fmt.Fprintf(&b, "[%02d:%02d.%02d]%s\n", ms/60000, ms/1000%60, ms%1000/10, l.Text)
	}
	return b.String()
}

// ---- parsing ----

var (
	lrcStamp  = regexp.MustCompile(`\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]`)
	wordStamp = regexp.MustCompile(`<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>`)
	// Credit lines lyric sites put before the song ("作词 : n-buna").
	creditLine = regexp.MustCompile(`(?i)^\s*(作?词|作?詞|作?曲|编曲|編曲|制作人?|製作人?|混音|母带|和声|吉他|贝斯|鼓|演唱|原唱|lyrics?|lyricist|composer|arranger|producer|vocals?)\s*[:：]`)
)

func stampSeconds(m []string) float64 {
	min, _ := strconv.Atoi(m[1])
	sec, _ := strconv.Atoi(m[2])
	frac := 0.0
	if m[3] != "" {
		f, _ := strconv.Atoi(m[3])
		frac = float64(f) / math.Pow(10, float64(len(m[3])))
	}
	return float64(min*60+sec) + frac
}

// parseLRC reads LRC, including enhanced word stamps "<mm:ss.xx>word" and the translation
// convention of a second line with the same time. Plain text comes back as Plain.
func parseLRC(text string) lyricsDoc {
	text = strings.TrimPrefix(text, string(rune(0xFEFF)))
	var lines []lyricLine
	for _, raw := range strings.Split(strings.ReplaceAll(text, "\r", ""), "\n") {
		stamps := lrcStamp.FindAllStringSubmatchIndex(raw, -1)
		if len(stamps) == 0 || stamps[0][0] != strings.IndexByte(raw, '[') {
			continue
		}
		end := 0
		var times []float64
		for _, s := range stamps {
			if s[0] != end && strings.TrimSpace(raw[end:s[0]]) != "" {
				break
			}
			times = append(times, stampSeconds(substrings(raw, s)))
			end = s[1]
		}
		body := raw[end:]
		words := parseWordStamps(body)
		if words != nil {
			body = ""
			for _, w := range words {
				body += w.Text
			}
		}
		for _, t := range times {
			lines = append(lines, lyricLine{T: t, Text: strings.TrimSpace(body), Words: words})
		}
	}
	if len(lines) == 0 {
		return lyricsDoc{Source: "local", Plain: strings.TrimSpace(text)}
	}
	sort.SliceStable(lines, func(i, j int) bool { return lines[i].T < lines[j].T })
	// A second line at the same moment is the translation of the first.
	out := lines[:0]
	for _, l := range lines {
		if n := len(out); n > 0 && out[n-1].T == l.T && out[n-1].Text != "" && out[n-1].Tr == "" && l.Words == nil {
			out[n-1].Tr = l.Text
			continue
		}
		out = append(out, l)
	}
	return finishLines(lyricsDoc{Source: "local", Synced: true}, out)
}

func substrings(s string, idx []int) []string {
	out := make([]string, len(idx)/2)
	for i := range out {
		if idx[2*i] >= 0 {
			out[i] = s[idx[2*i]:idx[2*i+1]]
		}
	}
	return out
}

// parseWordStamps splits "<00:01.00>Hel<00:01.30>lo <00:01.80>" into timed words; nil without stamps.
func parseWordStamps(body string) []lyricWord {
	idx := wordStamp.FindAllStringSubmatchIndex(body, -1)
	if len(idx) == 0 {
		return nil
	}
	var words []lyricWord
	for i, s := range idx {
		t := stampSeconds(substrings(body, s))
		if n := len(words); n > 0 && words[n-1].D == 0 {
			words[n-1].D = t - words[n-1].T
		}
		next := len(body)
		if i+1 < len(idx) {
			next = idx[i+1][0]
		}
		if w := body[s[1]:next]; w != "" {
			words = append(words, lyricWord{T: t, Text: w})
		}
	}
	return words
}

// finishLines drops credit lines, fills line ends and marks word sync.
func finishLines(d lyricsDoc, lines []lyricLine) lyricsDoc {
	kept := lines[:0]
	for _, l := range lines {
		if creditLine.MatchString(l.Text) {
			continue
		}
		kept = append(kept, l)
	}
	for i := range kept {
		l := &kept[i]
		if n := len(l.Words); n > 0 {
			d.Words = true
			if e := l.Words[n-1].T + l.Words[n-1].D; e > l.End {
				l.End = e
			}
		}
		if l.End == 0 && i+1 < len(kept) {
			l.End = kept[i+1].T
		}
	}
	// Leading and trailing blank lines carry nothing.
	for len(kept) > 0 && kept[0].Text == "" {
		kept = kept[1:]
	}
	for len(kept) > 0 && kept[len(kept)-1].Text == "" {
		kept = kept[:len(kept)-1]
	}
	d.Lines = kept
	if len(kept) == 0 {
		return lyricsDoc{}
	}
	return d
}

var krcKey = []byte{64, 71, 97, 119, 94, 50, 116, 71, 81, 54, 49, 45, 206, 210, 110, 105}

// decodeKRC turns KuGou's encrypted base64 "krc1" payload into its text.
func decodeKRC(content string) (string, error) {
	b, err := base64.StdEncoding.DecodeString(content)
	if err != nil {
		return "", err
	}
	if len(b) < 4 || string(b[:4]) != "krc1" {
		return "", errors.New("not a krc file")
	}
	b = b[4:]
	for i := range b {
		b[i] ^= krcKey[i%len(krcKey)]
	}
	z, err := zlib.NewReader(bytes.NewReader(b))
	if err != nil {
		return "", err
	}
	defer z.Close()
	out, err := io.ReadAll(io.LimitReader(z, 2<<20))
	return string(out), err
}

var (
	krcLine = regexp.MustCompile(`^\[(\d+),(\d+)\](.*)$`)
	krcWord = regexp.MustCompile(`<(\d+),(\d+),\d+>([^<]*)`)
	krcLang = regexp.MustCompile(`\[language:([^\]]*)\]`)
)

// parseKRC reads KuGou's word-timed lyrics; its language tag carries translation (type 1) and
// romanization (type 0), one entry per lyric line.
func parseKRC(text string) lyricsDoc {
	var lines []lyricLine
	for _, raw := range strings.Split(strings.ReplaceAll(text, "\r", ""), "\n") {
		m := krcLine.FindStringSubmatch(raw)
		if m == nil {
			continue
		}
		start, _ := strconv.Atoi(m[1])
		dur, _ := strconv.Atoi(m[2])
		l := lyricLine{T: float64(start) / 1000, End: float64(start+dur) / 1000}
		for _, w := range krcWord.FindAllStringSubmatch(m[3], -1) {
			off, _ := strconv.Atoi(w[1])
			d, _ := strconv.Atoi(w[2])
			l.Words = append(l.Words, lyricWord{T: float64(start+off) / 1000, D: float64(d) / 1000, Text: w[3]})
			l.Text += w[3]
		}
		l.Text = strings.TrimSpace(l.Text)
		lines = append(lines, l)
	}
	if m := krcLang.FindStringSubmatch(text); m != nil {
		var lang struct {
			Content []struct {
				Type         int        `json:"type"`
				LyricContent [][]string `json:"lyricContent"`
			} `json:"content"`
		}
		if raw, err := base64.StdEncoding.DecodeString(m[1]); err == nil && json.Unmarshal(raw, &lang) == nil {
			for _, c := range lang.Content {
				for i, parts := range c.LyricContent {
					if i >= len(lines) {
						break
					}
					s := strings.TrimSpace(strings.Join(parts, ""))
					if c.Type == 1 {
						lines[i].Tr = s
					} else if c.Type == 0 {
						lines[i].Roma = strings.Join(strings.Fields(strings.Join(parts, "")), " ")
					}
				}
			}
		}
	}
	// KuGou opens with a "Title - Artist" line timed like a lyric.
	if len(lines) > 0 && strings.Contains(lines[0].Text, " - ") && lines[0].T < 1 {
		lines = lines[1:]
	}
	return finishLines(lyricsDoc{Source: "kugou", Synced: true}, lines)
}

// ---- matching ----

var bracketed = regexp.MustCompile(`[(（\[【「『].*?[)）\]】」』]`)

// normName folds width and case and drops punctuation and "(Live)"-style notes, so tag spellings meet
// site spellings: "ヨルシカ (Yorushika)" and "ヨルシカ" both become "ヨルシカ".
func normName(s string) string {
	s = norm.NFKC.String(strings.ToLower(s))
	s = bracketed.ReplaceAllString(s, " ")
	if i := strings.Index(s, " - "); i > 0 {
		s = s[:i] // "Song - Remastered 2011"
	}
	for _, sep := range []string{" feat.", " ft.", " featuring "} {
		if i := strings.Index(s, sep); i > 0 {
			s = s[:i]
		}
	}
	return strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			return r
		}
		return -1
	}, s)
}

func namesMatch(a, b string) bool {
	a, b = normName(a), normName(b)
	if a == "" || b == "" {
		return a == b
	}
	return a == b || strings.Contains(a, b) || strings.Contains(b, a)
}

type lyricQuery struct {
	Title, Artist, Album string
	DurationMs           int
}

// matches says a site's song is this one: same title, a shared artist and, when both lengths are
// known, within three seconds (a live take or a radio edit is a different recording).
func (q lyricQuery) matches(title, artist string, durationMs int) bool {
	if !namesMatch(q.Title, title) {
		return false
	}
	if q.Artist != "" && artist != "" && !namesMatch(q.Artist, artist) {
		return false
	}
	return sameLength(q.DurationMs, durationMs)
}

// sameLength says two lengths in milliseconds are of one recording: within three seconds, or unknown.
// Under five seconds is a misread length, not a song; treat it as unknown.
func sameLength(a, b int) bool {
	return a <= 5000 || b <= 5000 || abs(a-b) <= 3000
}

// named is the query without its length: a take of another length (a live one) is still the song.
func (q lyricQuery) named() lyricQuery {
	return lyricQuery{Title: q.Title, Artist: q.Artist}
}

// maxTakes is how many takes of a song are read from each provider, as the Nekoland dock reads.
const maxTakes = 3

// takes gathers a provider's takes of a song, one per length.
type takes []lyricsDoc

func (t takes) full() bool { return len(t) >= maxTakes }

// has says a take of this length (within a second) is already taken.
func (t takes) has(durationMs int) bool {
	for _, d := range t {
		if math.Abs(d.Duration*1000-float64(durationMs)) < 1000 {
			return true
		}
	}
	return false
}

// wants says a site's song, named title by artist and durationMs long, is a take of the song asked
// by q and of a length not yet taken.
func (t takes) wants(q lyricQuery, title, artist string, durationMs int) bool {
	return q.matches(title, artist, durationMs) && !t.has(durationMs)
}

func (t takes) result() ([]lyricsDoc, error) {
	if len(t) == 0 {
		return nil, errNoLyrics
	}
	return t, nil
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// ---- providers ----

// Endpoints, variables so tests can point them at a fake server.
var (
	kugouSearchURL   = "https://krcs.kugou.com/search"
	kugouDownloadURL = "https://lyrics.kugou.com/download"
	kugouSongsURL    = "https://mobileservice.kugou.com/api/v3/search/song"
	neteaseSearchURL = "https://music.163.com/api/search/get"
	neteaseLyricURL  = "https://music.163.com/api/song/lyric"
	lrclibURL        = "https://lrclib.net/api"
)

var lyricsHTTP = &http.Client{Timeout: 8 * time.Second}

func getJSON(ctx context.Context, u string, out any) error {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", "NekoCloud/"+version+" (https://github.com/KoukeNeko/neko-cloud)")
	if strings.Contains(u, "163.com") {
		req.Header.Set("Referer", "https://music.163.com")
	}
	res, err := lyricsHTTP.Do(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	if res.StatusCode == 404 {
		return errNoLyrics
	}
	if res.StatusCode != 200 {
		return fmt.Errorf("%s: %s", req.URL.Host, res.Status)
	}
	return json.NewDecoder(io.LimitReader(res.Body, 4<<20)).Decode(out)
}

// errNoLyrics is a clean "this site has nothing for the song", as opposed to the site being down.
var errNoLyrics = errors.New("no lyrics")

type kugouCandidate struct {
	ID        string `json:"id"`
	AccessKey string `json:"accesskey"`
	Song      string `json:"song"`
	Singer    string `json:"singer"`
	Duration  int    `json:"duration"`
}

// kugouCandidates asks KuGou's lyric search, by keyword or by a song's hash.
func kugouCandidates(ctx context.Context, v url.Values) ([]kugouCandidate, error) {
	v.Set("ver", "1")
	v.Set("man", "yes")
	v.Set("client", "mobi")
	var found struct {
		Candidates []kugouCandidate `json:"candidates"`
	}
	err := getJSON(ctx, kugouSearchURL+"?"+v.Encode(), &found)
	return found.Candidates, err
}

func fetchKugou(ctx context.Context, q lyricQuery) ([]lyricsDoc, error) {
	v := url.Values{"keyword": {strings.TrimSpace(q.Artist + " " + q.Title)}, "hash": {""}}
	if q.DurationMs > 0 {
		v.Set("duration", strconv.Itoa(q.DurationMs))
	}
	found, err := kugouCandidates(ctx, v)
	if err != nil {
		return nil, err
	}
	var got takes
	take := func(c kugouCandidate, durationMs int, album string) error {
		var dl struct {
			Content string `json:"content"`
		}
		v := url.Values{"ver": {"1"}, "client": {"pc"}, "id": {c.ID}, "accesskey": {c.AccessKey}, "fmt": {"krc"}, "charset": {"utf8"}}
		if err := getJSON(ctx, kugouDownloadURL+"?"+v.Encode(), &dl); err != nil {
			return err
		}
		if text, err := decodeKRC(dl.Content); err == nil {
			if d := parseKRC(text); d.rank() > 0 {
				d.Duration, d.Album = float64(durationMs)/1000, album
				got = append(got, d)
			}
		}
		return nil
	}
	for _, c := range found {
		if got.full() || got.has(c.Duration) || !q.named().matches(c.Song, c.Singer, c.Duration) {
			continue
		}
		if err := take(c, c.Duration, ""); err != nil {
			return got, err
		}
	}
	if len(got) > 0 {
		return got, nil
	}
	// The lyric search knows songs only by its own names; the song search knows more of them (it
	// names 詩書きとコーヒー 诗书きとコーヒー). A song there is this one by its title, or by its
	// artist and its length to the second, as the Nekoland dock judges.
	var songs struct {
		Data struct {
			Info []struct {
				Hash     string `json:"hash"`
				Song     string `json:"songname"`
				Singer   string `json:"singername"`
				Album    string `json:"album_name"`
				Duration int    `json:"duration"` // seconds
			} `json:"info"`
		} `json:"data"`
	}
	if err := getJSON(ctx, kugouSongsURL+"?"+url.Values{"keyword": {q.Title}, "pagesize": {"10"}, "format": {"json"}, "showtype": {"1"}}.Encode(), &songs); err != nil {
		return nil, err
	}
	for _, s := range songs.Data.Info {
		ms, singer := s.Duration*1000, strings.ReplaceAll(s.Singer, "、", " ")
		exact := q.DurationMs > 5000 && abs(ms-q.DurationMs) <= 1000 && namesMatch(q.Artist, singer)
		if s.Hash == "" || got.full() || got.has(ms) || !(q.named().matches(s.Song, singer, ms) || exact) {
			continue
		}
		found, err := kugouCandidates(ctx, url.Values{"hash": {s.Hash}, "duration": {strconv.Itoa(ms)}, "keyword": {""}})
		if err != nil {
			return got, err
		}
		if len(found) > 0 {
			if err := take(found[0], ms, s.Album); err != nil {
				return got, err
			}
		}
	}
	return got.result()
}

func fetchNetease(ctx context.Context, q lyricQuery) ([]lyricsDoc, error) {
	var found struct {
		Result struct {
			Songs []struct {
				ID       int64  `json:"id"`
				Name     string `json:"name"`
				Duration int    `json:"duration"`
				Artists  []struct {
					Name string `json:"name"`
				} `json:"artists"`
			} `json:"songs"`
		} `json:"result"`
	}
	v := url.Values{"s": {strings.TrimSpace(q.Title + " " + q.Artist)}, "type": {"1"}, "limit": {"10"}}
	if err := getJSON(ctx, neteaseSearchURL+"?"+v.Encode(), &found); err != nil {
		return nil, err
	}
	var got takes
	for _, s := range found.Result.Songs {
		artists := make([]string, len(s.Artists))
		for i, a := range s.Artists {
			artists[i] = a.Name
		}
		if got.full() || !got.wants(q.named(), s.Name, strings.Join(artists, " "), s.Duration) {
			continue
		}
		var ly struct {
			Lrc     struct{ Lyric string } `json:"lrc"`
			Tlyric  struct{ Lyric string } `json:"tlyric"`
			Romalrc struct{ Lyric string } `json:"romalrc"`
			Nolyric bool                   `json:"nolyric"`
		}
		v := url.Values{"id": {strconv.FormatInt(s.ID, 10)}, "lv": {"1"}, "tv": {"-1"}, "rv": {"1"}}
		if err := getJSON(ctx, neteaseLyricURL+"?"+v.Encode(), &ly); err != nil {
			return got, err
		}
		if ly.Nolyric || strings.Contains(ly.Lrc.Lyric, "纯音乐，请欣赏") {
			continue
		}
		d := parseLRC(ly.Lrc.Lyric)
		d.Source = "netease"
		d.Duration = float64(s.Duration) / 1000
		if !d.Synced {
			got = append(got, d)
			continue
		}
		// Translation and romaji are separate LRC files timed to the same lines.
		extra := func(text string, set func(*lyricLine, string)) {
			byTime := map[int]string{}
			for _, l := range parseLRC(text).Lines {
				byTime[int(math.Round(l.T*1000))] = l.Text
			}
			for i := range d.Lines {
				if s, ok := byTime[int(math.Round(d.Lines[i].T*1000))]; ok && s != "" {
					set(&d.Lines[i], s)
				}
			}
		}
		extra(ly.Tlyric.Lyric, func(l *lyricLine, s string) { l.Tr = s })
		extra(ly.Romalrc.Lyric, func(l *lyricLine, s string) { l.Roma = s })
		got = append(got, d)
	}
	return got.result()
}

type lrclibRecord struct {
	TrackName    string  `json:"trackName"`
	ArtistName   string  `json:"artistName"`
	AlbumName    string  `json:"albumName"`
	Duration     float64 `json:"duration"`
	Instrumental bool    `json:"instrumental"`
	PlainLyrics  string  `json:"plainLyrics"`
	SyncedLyrics string  `json:"syncedLyrics"`
}

func (r lrclibRecord) doc() lyricsDoc {
	d := parseLRC(r.SyncedLyrics)
	if !d.Synced {
		d = lyricsDoc{Plain: strings.TrimSpace(r.PlainLyrics)}
	}
	d.Source = "lrclib"
	d.Duration = r.Duration
	d.Album = r.AlbumName
	return d
}

// fetchLrclib returns the take timed to this recording, when LRCLIB has one, then every other take of
// the song whatever its length (a live or radio version), which a client can align by hand.
func fetchLrclib(ctx context.Context, q lyricQuery) ([]lyricsDoc, error) {
	v := url.Values{"track_name": {q.Title}, "artist_name": {q.Artist}}
	if q.Album != "" {
		v.Set("album_name", q.Album)
	}
	if q.DurationMs > 0 {
		v.Set("duration", strconv.Itoa(int(math.Round(float64(q.DurationMs)/1000))))
	}
	var takes []lyricsDoc
	var rec lrclibRecord
	err := getJSON(ctx, lrclibURL+"/get?"+v.Encode(), &rec)
	if err == nil && !rec.Instrumental && rec.doc().rank() > 0 {
		takes = append(takes, rec.doc())
	}
	if err != nil && !errors.Is(err, errNoLyrics) {
		return nil, err
	}
	// /get wants an exact album and length; search is looser, so check each hit's names ourselves.
	var hits []lrclibRecord
	if err := getJSON(ctx, lrclibURL+"/search?"+url.Values{"track_name": {q.Title}, "artist_name": {q.Artist}}.Encode(), &hits); err != nil {
		return takes, err
	}
	for _, h := range hits {
		if !h.Instrumental && q.named().matches(h.TrackName, h.ArtistName, 0) && h.doc().rank() > 0 {
			takes = append(takes, h.doc())
		}
	}
	if len(takes) == 0 {
		return nil, errNoLyrics
	}
	return takes, nil
}

// one makes a provider that finds a single take into one of the list lyricProviders hold.
func one(fetch func(context.Context, lyricQuery) (lyricsDoc, error)) func(context.Context, lyricQuery) ([]lyricsDoc, error) {
	return func(ctx context.Context, q lyricQuery) ([]lyricsDoc, error) {
		d, err := fetch(ctx, q)
		return []lyricsDoc{d}, err
	}
}

// lyricProviders run together; on a tie in kind, the earlier one wins, so Apple Music's word timing
// (Better Lyrics, LyricsPlus) comes before BiniLyrics' and the Chinese sites'.
var lyricProviders = []struct {
	name  string
	fetch func(context.Context, lyricQuery) ([]lyricsDoc, error)
}{
	{"betterlyrics", one(fetchBetterLyrics)}, {"lyricsplus", one(fetchLyricsPlus)}, {"binilyrics", fetchBiniLyrics},
	{"kugou", fetchKugou}, {"qq", fetchQQ}, {"netease", fetchNetease}, {"lrclib", fetchLrclib},
}

//go:embed s2t.txt
var s2tTable string

var s2t = sync.OnceValue(func() map[rune]rune {
	m := map[rune]rune{}
	for _, line := range strings.Split(s2tTable, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "\t")
		if ok && !strings.HasPrefix(k, "#") {
			m[[]rune(k)[0]] = []rune(v)[0]
		}
	}
	return m
})

// toTraditional writes KuGou's and NetEase's Simplified Chinese translations in Traditional characters.
// shortcut: one character at a time, so a simplified character with two traditional forms (发: 發/髮)
// always takes the common one; use OpenCC's phrase tables if a wrong form shows up often.
func toTraditional(s string) string {
	m := s2t()
	return strings.Map(func(r rune) rune {
		if t, ok := m[r]; ok {
			return t
		}
		return r
	}, s)
}

// fetchOnline asks every provider at once and keeps each usable match. failed reports that a provider
// could not be reached, so an empty answer is not remembered as "no lyrics".
func fetchOnline(ctx context.Context, q lyricQuery) (matches []lyricsDoc, failed bool) {
	if q.Title == "" {
		return nil, false
	}
	ctx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	docs := make([][]lyricsDoc, len(lyricProviders))
	errs := make([]error, len(lyricProviders))
	var wg sync.WaitGroup
	for i, p := range lyricProviders {
		wg.Go(func() { docs[i], errs[i] = p.fetch(ctx, q) })
	}
	wg.Wait()
	for i, takes := range docs {
		if errs[i] != nil && !errors.Is(errs[i], errNoLyrics) {
			failed = true
		}
		for _, d := range takes {
			if d.rank() > 0 {
				for i := range d.Lines {
					d.Lines[i].Tr = toTraditional(d.Lines[i].Tr)
				}
				matches = append(matches, d)
			}
		}
	}
	return matches, failed
}

// ---- serving ----

type cachedLyrics struct {
	lyricsDoc
	Options []lyricsDoc `json:"options"`
	Partial bool        `json:"partial,omitempty"`
	Asked   []string    `json:"asked,omitempty"` // the providers that were asked
	// Takes marks rows written since every LRCLIB take and each take's length are kept; older
	// rows are asked again once.
	Takes bool `json:"takes,omitempty"`
}

// askedAll says no provider was added since the row was written; a new one is asked once.
func (c cachedLyrics) askedAll() bool {
	if !c.Takes {
		return false
	}
	for _, p := range lyricProviders {
		if !slices.Contains(c.Asked, p.name) {
			return false
		}
	}
	return true
}

func providerNames() []string {
	names := make([]string, len(lyricProviders))
	for i, p := range lyricProviders {
		names[i] = p.name
	}
	return names
}

func (s *Server) readCachedLyrics(ctx context.Context, trackID string) (cached cachedLyrics, fetched time.Time, legacy bool) {
	var raw []byte
	err := s.db.QueryRow(ctx, `SELECT body, fetched_at FROM track_lyrics WHERE track_id::text = $1`, trackID).
		Scan(&raw, &fetched)
	if err != nil || json.Unmarshal(raw, &cached) != nil {
		return cachedLyrics{}, time.Time{}, false
	}
	legacy = cached.Options == nil
	if legacy && cached.lyricsDoc.rank() > 0 {
		cached.Options = []lyricsDoc{cached.lyricsDoc}
	}
	return cached, fetched, legacy
}

// Asking for source choices refreshes legacy single-result rows once.
func (s *Server) onlineLyrics(ctx context.Context, trackID string, q lyricQuery, discover, refresh bool) []lyricsDoc {
	cached, fetched, legacy := s.readCachedLyrics(ctx, trackID)
	age := time.Since(fetched)
	if !refresh && (!legacy || !discover) && cached.askedAll() {
		if (!cached.Partial && (len(cached.Options) > 0 || age < 72*time.Hour)) ||
			(cached.Partial && age < 15*time.Minute) {
			return cached.Options
		}
	}
	matches, failed := fetchOnline(ctx, q)
	if failed {
		for _, old := range cached.Options {
			found := false
			for _, fresh := range matches {
				found = found || fresh.Source == old.Source
			}
			if !found {
				matches = append(matches, old)
			}
		}
	}
	if ctx.Err() != nil || (len(matches) == 0 && failed) {
		return matches
	}
	if matches == nil {
		matches = []lyricsDoc{}
	}
	options := distinctLyricOptions(append([]lyricsDoc(nil), matches...), q.DurationMs)
	var best lyricsDoc
	if len(options) > 0 {
		best = options[0]
	}
	if body, err := json.Marshal(cachedLyrics{lyricsDoc: best, Options: matches, Partial: failed, Asked: providerNames(), Takes: true}); err == nil {
		s.db.Exec(ctx, `INSERT INTO track_lyrics (track_id, source, body) VALUES ($1::uuid, $2, $3)
			ON CONFLICT (track_id) DO UPDATE SET source = EXCLUDED.source, body = EXCLUDED.body, fetched_at = now()`, trackID, best.Source, body)
	}
	return matches
}

// distinctLyricOptions puts the takes of this recording (durationMs long) first, the most detailed
// first among them, and leaves out repeats: a source's take of the same length and number of lines,
// or the same lines.
func distinctLyricOptions(docs []lyricsDoc, durationMs int) []lyricsDoc {
	sort.SliceStable(docs, func(i, j int) bool {
		if a, b := docs[i].fits(durationMs), docs[j].fits(durationMs); a != b {
			return a
		}
		return docs[i].rank() > docs[j].rank()
	})
	out := docs[:0]
	for _, doc := range docs {
		if doc.rank() == 0 {
			continue
		}
		duplicate := false
		for _, existing := range out {
			if (existing.Source == doc.Source && math.Round(existing.Duration) == math.Round(doc.Duration) &&
				len(existing.Lines) == len(doc.Lines) && existing.Plain == doc.Plain) ||
				(existing.Synced == doc.Synced && existing.Plain == doc.Plain && reflect.DeepEqual(existing.Lines, doc.Lines)) {
				duplicate = true
				break
			}
		}
		if !duplicate {
			out = append(out, doc)
		}
	}
	return out
}
