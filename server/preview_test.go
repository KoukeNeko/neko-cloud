package main

import (
	"bytes"
	"encoding/binary"
	"slices"
	"testing"
)

func TestAudioPeaks(t *testing.T) {
	// 1 s of silence then 1 s at half volume, 4 kHz mono s16le.
	var pcm bytes.Buffer
	for i := 0; i < 8000; i++ {
		v := int16(0)
		if i >= 4000 {
			v = -16000
		}
		binary.Write(&pcm, binary.LittleEndian, v)
	}
	got, err := audioPeaks(&pcm, 4)
	if err != nil {
		t.Fatal(err)
	}
	if want := []int{0, 0, 100, 100}; !slices.Equal(got, want) {
		t.Fatalf("peaks = %v, want %v", got, want)
	}

	// Fewer chunks than bars still fills every bar without panicking.
	short := bytes.NewReader(make([]byte, 200))
	if got, err := audioPeaks(short, 4); err != nil || len(got) != 4 {
		t.Fatalf("short peaks = %v, %v", got, err)
	}
}
