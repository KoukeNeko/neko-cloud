package main

import "testing"

func TestJapaneseLyricReadings(t *testing.T) {
	doc := parseLRC("[00:01.00]<00:01.00>君<00:01.50>の名前\n[00:01.00]你的名字\n[00:02.00]東京\n[00:03.00]ありがとう")
	lines := japaneseLyricReadings(doc)
	if len(lines) != 3 || lines[0].Kana != "キミノナマエ" || lines[1].Kana != "トウキョウ" || lines[2].Kana != "" {
		t.Fatalf("unexpected readings: %+v", lines)
	}
	if lines[0].Text != "君の名前" || lines[0].Tr != "你的名字" || len(lines[0].Words) != 2 || lines[0].Words[1].T != 1.5 || doc.Lines[0].Kana != "" {
		t.Fatalf("reading changed the original, translation or timing: %+v", lines[0])
	}
	if lines := japaneseLyricReadings(parseLRC("今天下雨\n明天放晴")); len(lines) != 0 {
		t.Fatalf("added Japanese readings to Chinese lyrics: %+v", lines)
	}
	if lines := japaneseLyricReadings(parseLRC("君の名前\n\n東京")); len(lines) != 3 || lines[0].Kana != "キミノナマエ" || lines[1].Text != "" {
		t.Fatalf("lost a plain-text line or its reading: %+v", lines)
	}
	doc = parseTTML(`<tt xml:lang="ja-JP"><body><p begin="1s">東京</p></body></tt>`)
	if lines := japaneseLyricReadings(doc); len(lines) != 1 || lines[0].Kana != "トウキョウ" {
		t.Fatalf("missed the declared Japanese language: %+v", lines)
	}
}
