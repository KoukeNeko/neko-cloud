package main

import (
	"strings"
	"sync"
	"unicode"

	"github.com/ikawaha/kagome-dict/ipa"
	"github.com/ikawaha/kagome/v2/tokenizer"
)

var japaneseLyricTokenizer = sync.OnceValues(func() (*tokenizer.Tokenizer, error) {
	return tokenizer.New(ipa.Dict(), tokenizer.OmitBosEos())
})

func japaneseLyricReadings(doc lyricsDoc) []lyricLine {
	lines := doc.Lines
	if !doc.Synced && len(lines) == 0 && doc.Plain != "" {
		for _, text := range strings.Split(strings.ReplaceAll(doc.Plain, "\r", ""), "\n") {
			lines = append(lines, lyricLine{Text: text})
		}
	}
	if len(lines) == 0 || len(lines) > 2000 {
		return doc.Lines
	}
	language, _, _ := strings.Cut(strings.ToLower(strings.TrimSpace(doc.Language)), "-")
	if language != "" && language != "ja" {
		return doc.Lines
	}
	isJapanese := language == "ja"
	for _, line := range lines {
		if strings.ContainsFunc(line.Text, func(r rune) bool {
			return unicode.IsLetter(r) && unicode.In(r, unicode.Hiragana, unicode.Katakana)
		}) {
			isJapanese = true
			break
		}
	}
	if !isJapanese {
		return doc.Lines
	}
	out := append([]lyricLine(nil), lines...)
	type reading struct {
		kana string
		ruby []lyricRuby
	}
	cache := make(map[string]reading)
	annotated := false
	for i, line := range lines {
		if len(line.Text) > 2048 || !strings.ContainsFunc(line.Text, isKanji) {
			continue
		}
		r, ok := cache[line.Text]
		if !ok {
			r.kana, r.ruby = katakanaReading(line.Text)
			cache[line.Text] = r
		}
		out[i].Kana, out[i].Ruby = r.kana, r.ruby
		annotated = annotated || r.kana != ""
	}
	if !annotated {
		return doc.Lines
	}
	return out
}

func isKanji(r rune) bool {
	return unicode.Is(unicode.Han, r)
}

func toKatakana(r rune) rune {
	if (r >= 'ぁ' && r <= 'ゖ') || r == 'ゝ' || r == 'ゞ' {
		return r + 'ァ' - 'ぁ'
	}
	return r
}

// katakanaReading is the line read in katakana, and the line cut into pieces with each kanji run's reading;
// both are empty when the dictionary knows none of its kanji.
func katakanaReading(text string) (string, []lyricRuby) {
	analyzer, err := japaneseLyricTokenizer()
	if err != nil {
		return "", nil
	}
	var out, joined strings.Builder
	var ruby []lyricRuby
	add := func(piece lyricRuby) {
		joined.WriteString(piece.Text)
		if n := len(ruby); piece.Kana == "" && n > 0 && ruby[n-1].Kana == "" {
			ruby[n-1].Text += piece.Text
			return
		}
		ruby = append(ruby, piece)
	}
	annotated := false
	for _, token := range analyzer.Tokenize(text) {
		surface := token.Surface
		if reading, ok := token.Reading(); ok && reading != "" && reading != "*" && strings.ContainsFunc(surface, isKanji) {
			out.WriteString(reading)
			for _, piece := range rubyPieces(surface, reading) {
				add(piece)
			}
			annotated = true
			continue
		}
		out.WriteString(strings.Map(toKatakana, surface))
		add(lyricRuby{Text: surface})
	}
	if !annotated {
		return "", nil
	}
	if joined.String() != text {
		// The tokenizer dropped or changed characters, so the pieces no longer spell the line.
		ruby = nil
	}
	return out.String(), ruby
}

// rubyPieces cuts one word into kanji runs with their readings and the kana around them,
// so 歩く reads アル over 歩 and 取り扱い reads ト and アツカ over its two kanji.
func rubyPieces(surface, reading string) []lyricRuby {
	s, r := []rune(surface), []rune(reading)
	head := 0
	for head < len(s) && head < len(r) && !isKanji(s[head]) && toKatakana(s[head]) == r[head] {
		head++
	}
	tail := 0
	for tail < len(s)-head && tail < len(r)-head && !isKanji(s[len(s)-1-tail]) && toKatakana(s[len(s)-1-tail]) == r[len(r)-1-tail] {
		tail++
	}
	var pieces []lyricRuby
	if head > 0 {
		pieces = append(pieces, lyricRuby{Text: string(s[:head])})
	}
	pieces = append(pieces, alignKanji(s[head:len(s)-tail], r[head:len(r)-tail])...)
	if tail > 0 {
		pieces = append(pieces, lyricRuby{Text: string(s[len(s)-tail:])})
	}
	return pieces
}

// alignKanji gives each kanji run the reading up to the kana that follows it,
// or the whole reading to the whole word when that kana is missing from the reading or found more than once.
func alignKanji(s, r []rune) []lyricRuby {
	whole := []lyricRuby{{Text: string(s), Kana: string(r)}}
	var pieces []lyricRuby
	at := 0
	for i := 0; i < len(s); {
		j := i
		for j < len(s) && isKanji(s[j]) == isKanji(s[i]) {
			j++
		}
		run := s[i:j]
		if !isKanji(s[i]) {
			kana := []rune(strings.Map(toKatakana, string(run)))
			if at+len(kana) > len(r) || string(r[at:at+len(kana)]) != string(kana) {
				return whole
			}
			pieces = append(pieces, lyricRuby{Text: string(run)})
			at += len(kana)
		} else {
			end := len(r)
			if j < len(s) {
				// The kana after the run ends its reading; seen twice (物の怪 モノノケ), the cut is a guess.
				next := toKatakana(s[j])
				end = -1
				for k := at + 1; k < len(r); k++ {
					if r[k] == next {
						if end >= 0 {
							return whole
						}
						end = k
					}
				}
			}
			if end <= at {
				return whole
			}
			pieces = append(pieces, lyricRuby{Text: string(run), Kana: string(r[at:end])})
			at = end
		}
		i = j
	}
	if at != len(r) {
		return whole
	}
	return pieces
}
