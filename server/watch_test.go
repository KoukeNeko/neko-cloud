package main

import (
	"path/filepath"
	"testing"
)

func TestWatchPathHelpers(t *testing.T) {
	root := filepath.Join(t.TempDir(), "lib")

	rel, ok := relUnderRoot(root, filepath.Join(root, "2026", "IMG_001.jpg"))
	if !ok || rel != "2026/IMG_001.jpg" {
		t.Fatalf("relUnderRoot inside = (%q, %v), want (%q, true)", rel, ok, "2026/IMG_001.jpg")
	}
	if _, ok := relUnderRoot(root, filepath.Join(filepath.Dir(root), "other", "a.jpg")); ok {
		t.Fatal("relUnderRoot accepted path outside root")
	}

	ignored := []string{
		".neko-part-abc123",
		"2026/.neko-part-abc123",
		".neko-trash/20260101-a.jpg",
		".neko-versions/a.jpg/1",
		"sub/@eaDir/thumb.jpg",
		"#recycle/a.jpg",
		".git/HEAD",
	}
	for _, p := range ignored {
		if !hasIgnoredComponent(p) {
			t.Errorf("hasIgnoredComponent(%q) = false, want true", p)
		}
	}

	kept := []string{
		"IMG_001.jpg",
		"2026/05/photo.heic",
		"Music/Album/01.flac",
		"notes.txt",
	}
	for _, p := range kept {
		if hasIgnoredComponent(p) {
			t.Errorf("hasIgnoredComponent(%q) = true, want false", p)
		}
	}
}
