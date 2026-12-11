package main

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/hex"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
)

// QQ Music's word-timed lyrics (QRC) are Triple-DES encrypted with QQ's own DES variant: the bit layout
// of Brad Conte's public-domain des.c, but with two S-box entries changed (marked below) and an altered
// key schedule, so crypto/des cannot read them.

var qqSbox = [8][64]byte{
	{14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
		4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13},
	{15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 15 /* standard: 14 */, 12, 0, 1, 10, 6, 9, 11, 5,
		0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9},
	{10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
		13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12},
	{7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
		10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 10 /* standard: 1 */, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14},
	{2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
		4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3},
	{12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
		9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13},
	{4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
		1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12},
	{13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
		7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11},
}

// Bit helpers in des.c's numbering: bit 0 is the most significant bit of a little-endian 32-bit word.
func qqBit(a []byte, b, c uint) uint32  { return uint32(a[b/32*4+3-b%32/8]>>(7-b%8)&1) << c }
func qqBitR(a uint32, b, c uint) uint32 { return (a >> (31 - b) & 1) << c }
func qqBitL(a uint32, b, c uint) uint32 { return (a << b & 0x80000000) >> c }

type qqKeys [16][6]byte

func qqKeySchedule(key []byte, decrypt bool) (ks qqKeys) {
	shifts := [16]uint{1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1}
	permC := [28]uint{56, 48, 40, 32, 24, 16, 8, 0, 57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18, 10, 2, 59, 51, 43, 35}
	permD := [28]uint{62, 54, 46, 38, 30, 22, 14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 60, 52, 44, 36, 28, 20, 12, 4, 27, 19, 11, 3}
	compress := [48]uint{13, 16, 10, 23, 0, 4, 2, 27, 14, 5, 20, 9, 22, 18, 11, 3, 25, 7, 15, 6, 26, 19, 12, 1,
		40, 51, 30, 36, 46, 54, 29, 39, 50, 44, 32, 47, 43, 48, 38, 55, 33, 52, 45, 41, 49, 35, 28, 31}
	var c, d uint32
	for i := range 28 {
		c |= qqBit(key, permC[i], uint(31-i))
		d |= qqBit(key, permD[i], uint(31-i))
	}
	for i := range 16 {
		c = (c<<shifts[i] | c>>(28-shifts[i])) & 0xfffffff0
		d = (d<<shifts[i] | d>>(28-shifts[i])) & 0xfffffff0
		k := i
		if decrypt {
			k = 15 - i
		}
		for j := range 24 {
			ks[k][j/8] |= byte(qqBitR(c, compress[j], uint(7-j%8)))
		}
		for j := 24; j < 48; j++ {
			ks[k][j/8] |= byte(qqBitR(d, compress[j]-27, uint(7-j%8)))
		}
	}
	return ks
}

func qqF(s uint32, k [6]byte) uint32 {
	t1 := qqBitL(s, 31, 0) | (s&0xf0000000)>>1 | qqBitL(s, 4, 5) | qqBitL(s, 3, 6) | (s&0x0f000000)>>3 | qqBitL(s, 8, 11) |
		qqBitL(s, 7, 12) | (s&0x00f00000)>>5 | qqBitL(s, 12, 17) | qqBitL(s, 11, 18) | (s&0x000f0000)>>7 | qqBitL(s, 16, 23)
	t2 := qqBitL(s, 15, 0) | (s&0x0000f000)<<15 | qqBitL(s, 20, 5) | qqBitL(s, 19, 6) | (s&0x00000f00)<<13 | qqBitL(s, 24, 11) |
		qqBitL(s, 23, 12) | (s&0x000000f0)<<11 | qqBitL(s, 28, 17) | qqBitL(s, 27, 18) | (s&0x0000000f)<<9 | qqBitL(s, 0, 23)
	x := [6]byte{byte(t1 >> 24), byte(t1 >> 16), byte(t1 >> 8), byte(t2 >> 24), byte(t2 >> 16), byte(t2 >> 8)}
	for i := range x {
		x[i] ^= k[i]
	}
	box := func(n int, six byte) uint32 {
		return uint32(qqSbox[n][six&32|(six&31)>>1|(six&1)<<4]) << (28 - 4*n)
	}
	s = box(0, x[0]>>2) | box(1, (x[0]&3)<<4|x[1]>>4) | box(2, (x[1]&15)<<2|x[2]>>6) | box(3, x[2]&63) |
		box(4, x[3]>>2) | box(5, (x[3]&3)<<4|x[4]>>4) | box(6, (x[4]&15)<<2|x[5]>>6) | box(7, x[5]&63)
	var out uint32
	for i, b := range [32]uint{15, 6, 19, 20, 28, 11, 27, 16, 0, 14, 22, 25, 4, 17, 30, 9, 1, 7, 23, 13, 31, 26, 2, 8, 18, 12, 29, 5, 21, 10, 3, 24} {
		out |= qqBitL(s, b, uint(i))
	}
	return out
}

func qqCrypt(in []byte, ks *qqKeys) [8]byte {
	var s0, s1 uint32
	for i := range uint(32) {
		row, col := i/8, i%8 // initial permutation: columns 57,49,…,1 then 59,…,3 and so on
		s0 |= qqBit(in, 57+2*row-8*col, 31-i)
		s1 |= qqBit(in, 56+2*row-8*col, 31-i)
	}
	for i := range 15 {
		s0, s1 = s1, qqF(s1, ks[i])^s0
	}
	s0 ^= qqF(s1, ks[15])
	var out [8]byte
	for k, idx := range [8]int{3, 2, 1, 0, 7, 6, 5, 4} { // final permutation
		base := uint(7 - k)
		for j := range uint(4) {
			out[idx] |= byte(qqBitR(s1, base+8*j, 7-2*j) | qqBitR(s0, base+8*j, 6-2*j))
		}
	}
	return out
}

var qrcKeys = sync.OnceValue(func() [3]qqKeys {
	key := []byte("!@#)(*$%123ZXC!@!@#)(NHL")
	return [3]qqKeys{qqKeySchedule(key[16:], true), qqKeySchedule(key[8:], false), qqKeySchedule(key[0:], true)}
})

// decodeQRC turns QQ's hex payload into text.
func decodeQRC(hexText string) (string, error) {
	raw, err := hex.DecodeString(strings.TrimSpace(hexText))
	if err != nil || len(raw)%8 != 0 || len(raw) == 0 {
		return "", errors.New("not a qrc payload")
	}
	ks := qrcKeys()
	out := make([]byte, 0, len(raw))
	for i := 0; i < len(raw); i += 8 {
		b := raw[i : i+8]
		for k := range ks {
			r := qqCrypt(b, &ks[k])
			b = r[:]
		}
		out = append(out, b...)
	}
	z, err := zlib.NewReader(bytes.NewReader(out))
	if err != nil {
		return "", err
	}
	defer z.Close()
	text, err := io.ReadAll(io.LimitReader(z, 2<<20))
	return string(text), err
}

var (
	qrcContent = regexp.MustCompile(`LyricContent="([^"]*)"`)
	qrcLine    = regexp.MustCompile(`^\[(\d+),(\d+)\](.*)$`)
	qrcWord    = regexp.MustCompile(`([^()]*)\((\d+),(\d+)\)`)
)

// parseQRC reads QRC: an XML wrapper whose LyricContent holds "[start,dur]word(start,dur)word(start,dur)",
// with absolute word times in milliseconds. Plain LRC (QQ's translations) is read as LRC.
func parseQRC(text string) lyricsDoc {
	if m := qrcContent.FindStringSubmatch(text); m != nil {
		text = html.UnescapeString(m[1])
	}
	var lines []lyricLine
	for _, raw := range strings.Split(strings.ReplaceAll(text, "\r", ""), "\n") {
		m := qrcLine.FindStringSubmatch(strings.TrimSpace(raw))
		if m == nil {
			continue
		}
		start, _ := strconv.Atoi(m[1])
		dur, _ := strconv.Atoi(m[2])
		l := lyricLine{T: float64(start) / 1000, End: float64(start+dur) / 1000}
		for _, w := range qrcWord.FindAllStringSubmatch(m[3], -1) {
			ws, _ := strconv.Atoi(w[2])
			wd, _ := strconv.Atoi(w[3])
			if w[1] == "" {
				continue
			}
			l.Words = append(l.Words, lyricWord{T: float64(ws) / 1000, D: float64(wd) / 1000, Text: w[1]})
			l.Text += w[1]
		}
		l.Text = strings.TrimSpace(l.Text)
		lines = append(lines, l)
	}
	if len(lines) == 0 {
		return parseLRC(text)
	}
	// QQ opens with a "Title - Artist" line timed like a lyric.
	if strings.Contains(lines[0].Text, " - ") && lines[0].T < 1 {
		lines = lines[1:]
	}
	return finishLines(lyricsDoc{Source: "qq", Synced: true}, lines)
}

var (
	qqSearchURL = "https://c.y.qq.com/soso/fcgi-bin/client_search_cp"
	qqLyricURL  = "https://c.y.qq.com/qqmusic/fcgi-bin/lyric_download.fcg"
	qqPart      = regexp.MustCompile(`<(content|contentts|contentroma)\b[^>]*><!\[CDATA\[([0-9A-Fa-f]*)\]\]>`)
)

func fetchQQ(ctx context.Context, q lyricQuery) ([]lyricsDoc, error) {
	var found struct {
		Data struct {
			Song struct {
				List []struct {
					SongID   int64  `json:"songid"`
					SongName string `json:"songname"`
					Interval int    `json:"interval"`
					Singer   []struct {
						Name string `json:"name"`
					} `json:"singer"`
				} `json:"list"`
			} `json:"song"`
		} `json:"data"`
	}
	v := url.Values{"w": {strings.TrimSpace(q.Title + " " + q.Artist)}, "format": {"json"}, "p": {"1"}, "n": {"10"}}
	if err := getJSON(ctx, qqSearchURL+"?"+v.Encode(), &found); err != nil {
		return nil, err
	}
	var got takes
	for _, s := range found.Data.Song.List {
		singers := make([]string, len(s.Singer))
		for i, x := range s.Singer {
			singers[i] = x.Name
		}
		if got.full() || !got.wants(q.named(), s.SongName, strings.Join(singers, " "), s.Interval*1000) {
			continue
		}
		body, err := getText(ctx, qqLyricURL+"?"+url.Values{"version": {"15"}, "miniversion": {"82"}, "lrctype": {"4"}, "musicid": {strconv.FormatInt(s.SongID, 10)}}.Encode())
		if err != nil {
			return got, err
		}
		parts := map[string]string{}
		for _, m := range qqPart.FindAllStringSubmatch(body, -1) {
			if m[2] != "" {
				if text, err := decodeQRC(m[2]); err == nil {
					parts[m[1]] = text
				}
			}
		}
		d := parseQRC(parts["content"])
		if d.rank() == 0 {
			continue
		}
		d.Source = "qq"
		d.Duration = float64(s.Interval)
		// Translation (LRC) and romanization (QRC) follow the same lines, a few milliseconds apart.
		attach := func(extra lyricsDoc, set func(*lyricLine, string)) {
			j := 0
			for i := range d.Lines {
				for j < len(extra.Lines) && extra.Lines[j].T < d.Lines[i].T-0.3 {
					j++
				}
				if j < len(extra.Lines) && extra.Lines[j].T < d.Lines[i].T+0.3 && extra.Lines[j].Text != "//" {
					set(&d.Lines[i], extra.Lines[j].Text)
				}
			}
		}
		attach(parseLRC(parts["contentts"]), func(l *lyricLine, s string) { l.Tr = s })
		attach(parseQRC(parts["contentroma"]), func(l *lyricLine, s string) { l.Roma = strings.Join(strings.Fields(s), " ") })
		got = append(got, d)
	}
	return got.result()
}

// getText fetches a page as text, with the Referer QQ wants.
func getText(ctx context.Context, u string) (string, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", u, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Referer", "https://y.qq.com")
	req.Header.Set("User-Agent", "NekoCloud/"+version+" (https://github.com/KoukeNeko/neko-cloud)")
	res, err := lyricsHTTP.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return "", fmt.Errorf("%s: %s", req.URL.Host, res.Status)
	}
	b, err := io.ReadAll(io.LimitReader(res.Body, 4<<20))
	return string(b), err
}
