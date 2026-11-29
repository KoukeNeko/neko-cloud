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
	cache := make(map[string]string)
	annotated := false
	for i, line := range lines {
		if len(line.Text) > 2048 || !strings.ContainsFunc(line.Text, isKanji) {
			continue
		}
		reading, ok := cache[line.Text]
		if !ok {
			reading = katakanaReading(line.Text)
			cache[line.Text] = reading
		}
		out[i].Kana = reading
		annotated = annotated || reading != ""
	}
	if !annotated {
		return doc.Lines
	}
	return out
}

func isKanji(r rune) bool {
	return unicode.Is(unicode.Han, r)
}

func katakanaReading(text string) string {
	analyzer, err := japaneseLyricTokenizer()
	if err != nil {
		return ""
	}
	var out strings.Builder
	annotated := false
	for _, token := range analyzer.Tokenize(text) {
		surface := token.Surface
		if strings.ContainsFunc(surface, isKanji) {
			if reading, ok := token.Reading(); ok && reading != "" && reading != "*" {
				surface = reading
				annotated = true
			}
		}
		for _, r := range surface {
			if (r >= 'ぁ' && r <= 'ゖ') || r == 'ゝ' || r == 'ゞ' {
				r += 'ァ' - 'ぁ'
			}
			out.WriteRune(r)
		}
	}
	if !annotated {
		return ""
	}
	return out.String()
}
