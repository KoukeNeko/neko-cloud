package main

import "testing"

// lrc.red's TTML: its own lrc: attributes in place of Apple's itunes: ones.
func TestBiniLyricsTTML(t *testing.T) {
	ttml := `<tt lrc:byModel="true" xmlns="http://www.w3.org/ns/ttml" xmlns:lrc="http://lrc.red/lyric-ttml-internal" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" lrc:timing="Word" xml:lang="en"><head><metadata><ttm:agent type="person" xml:id="v1"/></metadata></head><body dur="4:15.884"><div begin="0:00.982" end="0:06.118"><p begin="0:00.982" end="0:06.118" lrc:key="L1" ttm:agent="v1"><span begin="0:00.982" end="0:01.500">夢</span><span begin="0:01.500" end="0:02.000">ならば</span></p></div></body></tt>`
	d := parseTTML(ttml)
	if !d.Words || len(d.Lines) != 1 || d.Lines[0].Text != "夢ならば" || len(d.Lines[0].Words) != 2 {
		t.Fatalf("doc %+v", d)
	}
}
