package main

import (
	"io/fs"
	"log"
	"net/http"
	"os"
	"path"
	"sort"
	"time"
)

// Version history: overwriting a file keeps the old copy in .neko-versions/<path>/<stamp>.
// Versions travel with their file (move, trash, restore) and go when it is deleted for good.
const versionsDir = ".neko-versions"

// keepVersions is how many old copies a file keeps; older ones are deleted.
const keepVersions = 20

func versionDir(rel string) string { return versionsDir + "/" + rel }

// saveVersion moves the file at rel into its history and returns where it went, so a caller
// whose next step fails can put it back. rel is gone afterwards.
func saveVersion(root *os.Root, rel string) (string, error) {
	dir := versionDir(rel)
	if err := root.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	saved := freeName(root, dir, time.Now().Format(trashStamp))
	if err := root.Rename(rel, saved); err != nil {
		return "", err
	}
	// Pruning is housekeeping: failing it must not fail the save.
	des, err := fs.ReadDir(root.FS(), dir) // stamp names sort oldest first
	for i := 0; err == nil && i < len(des)-keepVersions; i++ {
		err = root.RemoveAll(dir + "/" + des[i].Name())
	}
	if err != nil {
		log.Printf("prune versions of %s: %v", rel, err)
	}
	return saved, nil
}

// moveVersions carries an item's history (a file's, or everything under a folder) to its new path.
func moveVersions(root *os.Root, from, to string) error {
	if _, err := root.Lstat(versionDir(from)); err != nil {
		return nil // no history
	}
	if err := root.RemoveAll(versionDir(to)); err != nil { // stale history of something deleted outside Neko
		return err
	}
	if err := root.MkdirAll(path.Dir(versionDir(to)), 0o755); err != nil {
		return err
	}
	return root.Rename(versionDir(from), versionDir(to))
}

func dropVersions(root *os.Root, rel string) error { return root.RemoveAll(versionDir(rel)) }

// listVersions is a file's old copies, newest first. Each path downloads with the normal file API.
func (s *Server) listVersions(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	defer root.Close()
	if _, err := root.Stat(rel); err != nil {
		return err
	}
	des, _ := fs.ReadDir(root.FS(), versionDir(rel)) // no folder = no versions
	out := []Entry{}
	for _, de := range des {
		info, err := de.Info()
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		out = append(out, Entry{Name: path.Base(rel), Path: versionDir(rel) + "/" + de.Name(), Size: info.Size(), Mtime: info.ModTime(), Lib: lib.ID})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path > out[j].Path })
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

// restoreVersion makes an old copy current again; the current copy becomes a version, so nothing is lost.
func (s *Server) restoreVersion(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path, Version string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	defer root.Close()
	ver := cleanRel(in.Version)
	if path.Dir(ver) != versionDir(rel) {
		return errBad("這不是這個檔案的版本")
	}
	if info, err := root.Lstat(ver); err != nil {
		return err
	} else if !info.Mode().IsRegular() {
		return errBad("這不是這個檔案的版本")
	}
	// Park the chosen copy first: saving the current one may prune the oldest versions.
	tmp := freeName(root, path.Dir(rel), ".neko-part-restore")
	if err := root.Rename(ver, tmp); err != nil {
		return err
	}
	var saved string
	if info, err := root.Stat(rel); err == nil && info.Mode().IsRegular() {
		if saved, err = saveVersion(root, rel); err != nil {
			root.Rename(tmp, ver)
			return err
		}
	}
	if err := root.Rename(tmp, rel); err != nil {
		root.Rename(tmp, ver) // undo both moves: nothing changed
		if saved != "" {
			root.Rename(saved, rel)
		}
		return err
	}
	s.indexPaths(r.Context(), root, lib.ID, rel)
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, rel, false, "modify", "")
	info, err := root.Stat(rel)
	if err != nil {
		return err
	}
	if lib.Photos || isAudio(rel) {
		if err := s.trackFile(r.Context(), lib.ID, rel, info); err != nil {
			return err
		}
	}
	writeJSON(w, 200, Entry{Name: info.Name(), Path: rel, Size: info.Size(), Mtime: info.ModTime(), Lib: lib.ID})
	return nil
}
