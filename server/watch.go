package main

import (
	"context"
	"io/fs"
	"log"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"github.com/fsnotify/fsnotify"
	"github.com/jackc/pgx/v5"
)

const (
	watchQuiet     = 1500 * time.Millisecond // let copies finish writing before hashing/thumbnailing
	watchMaxWait   = 10 * time.Second        // start indexing during large batch copies
	watchResync    = time.Minute             // pick up newly mounted disks or libraries added elsewhere
	watchDirLimit  = 16384                   // cap OS watches so giant libraries never exhaust inotify
	watchBatchFast = 32                      // above this many changed files, do a single full reindex + scan
)

// requestWatchRefresh wakes watchLoop to add/remove library roots immediately.
func (s *Server) requestWatchRefresh() {
	if s.watchKick == nil {
		return
	}
	select {
	case s.watchKick <- struct{}{}:
	default:
	}
}

type watchedLib struct {
	lib  Library
	root string // cleaned absolute path
	dirs map[string]struct{}
}

type watchPending struct {
	lib      Library
	rels     map[string]struct{}
	fullScan bool
	firstAt  time.Time
	lastAt   time.Time
}

// watchLoop listens for files manually added, modified, moved or removed in any storage library
// on disk (SMB, Finder, Explorer, rsync, etc.) and automatically updates file_index plus photo/video/music indexes.
func (s *Server) watchLoop(ctx context.Context) {
	w, err := fsnotify.NewWatcher()
	if err != nil {
		log.Printf("watch: disabled (%v); falling back to periodic reindex", err)
		return
	}
	defer w.Close()

	watched := map[string]*watchedLib{}  // libID -> state
	dirOwner := map[string]string{}      // abs dir -> libID
	pending := map[string]*watchPending{} // libID -> debounced changes
	warnedCap := false

	addTree := func(wl *watchedLib, start string) {
		filepath.WalkDir(start, func(p string, d fs.DirEntry, err error) error {
			if err != nil || !d.IsDir() {
				return nil
			}
			if p != wl.root && skipDir(d.Name()) {
				return filepath.SkipDir
			}
			if _, ok := wl.dirs[p]; ok {
				return nil
			}
			if len(dirOwner) >= watchDirLimit {
				if !warnedCap {
					log.Printf("watch: reached %d directory limit; periodic reindex will cover remaining folders", watchDirLimit)
					warnedCap = true
				}
				return filepath.SkipDir
			}
			if err := w.Add(p); err != nil {
				return nil
			}
			wl.dirs[p] = struct{}{}
			dirOwner[p] = wl.lib.ID
			return nil
		})
	}

	removeLib := func(id string) {
		wl, ok := watched[id]
		if !ok {
			return
		}
		for dir := range wl.dirs {
			_ = w.Remove(dir)
			delete(dirOwner, dir)
		}
		delete(watched, id)
		delete(pending, id)
	}

	syncLibraries := func() {
		rows, err := s.db.Query(ctx, `SELECT id, name, path, photos, photo_folder FROM libraries`)
		if err != nil {
			return
		}
		libs, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (Library, error) {
			var l Library
			return l, row.Scan(&l.ID, &l.Name, &l.Path, &l.Photos, &l.PhotoFolder)
		})
		if err != nil {
			return
		}
		alive := map[string]bool{}
		for _, l := range libs {
			alive[l.ID] = true
			cleanRoot := filepath.Clean(l.Path)
			wl, ok := watched[l.ID]
			if ok && (wl.root != cleanRoot || wl.lib.Photos != l.Photos) {
				removeLib(l.ID)
				ok = false
			}
			if !ok {
				wl = &watchedLib{lib: l, root: cleanRoot, dirs: map[string]struct{}{}}
				watched[l.ID] = wl
			}
			if fi, err := os.Stat(cleanRoot); err == nil && fi.IsDir() {
				addTree(wl, cleanRoot)
			}
		}
		for id := range watched {
			if !alive[id] {
				removeLib(id)
			}
		}
	}

	findOwner := func(p string) *watchedLib {
		p = filepath.Clean(p)
		if id, ok := dirOwner[p]; ok {
			return watched[id]
		}
		if id, ok := dirOwner[filepath.Dir(p)]; ok {
			return watched[id]
		}
		for _, wl := range watched {
			if _, ok := relUnderRoot(wl.root, p); ok {
				return wl
			}
		}
		return nil
	}

	markDirty := func(wl *watchedLib, rel string, full bool) {
		now := time.Now()
		p, ok := pending[wl.lib.ID]
		if !ok {
			p = &watchPending{lib: wl.lib, rels: map[string]struct{}{}, firstAt: now}
			pending[wl.lib.ID] = p
		}
		p.lastAt = now
		if full {
			p.fullScan = true
		} else if rel != "" && rel != "." {
			p.rels[rel] = struct{}{}
			if len(p.rels) > watchBatchFast {
				p.fullScan = true
			}
		}
	}

	syncLibraries()
	resyncTick := time.NewTicker(watchResync)
	defer resyncTick.Stop()
	flushTick := time.NewTicker(500 * time.Millisecond)
	defer flushTick.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-s.watchKick:
			syncLibraries()
		case <-resyncTick.C:
			syncLibraries()
		case err, ok := <-w.Errors:
			if !ok {
				return
			}
			log.Printf("watch error: %v", err)
		case ev, ok := <-w.Events:
			if !ok {
				return
			}
			if ev.Op == fsnotify.Chmod {
				continue
			}
			wl := findOwner(ev.Name)
			if wl == nil {
				continue
			}
			rel, ok := relUnderRoot(wl.root, ev.Name)
			if !ok || rel == "." || hasIgnoredComponent(rel) {
				continue
			}
			if ev.Has(fsnotify.Remove) || ev.Has(fsnotify.Rename) {
				if _, wasDir := wl.dirs[ev.Name]; wasDir {
					_ = w.Remove(ev.Name)
					delete(wl.dirs, ev.Name)
					delete(dirOwner, ev.Name)
				}
				markDirty(wl, rel, true)
				continue
			}
			if ev.Has(fsnotify.Create) {
				if fi, err := os.Lstat(ev.Name); err == nil && fi.IsDir() {
					addTree(wl, ev.Name)
					markDirty(wl, rel, true)
					continue
				}
			}
			if ev.Has(fsnotify.Create) || ev.Has(fsnotify.Write) {
				markDirty(wl, rel, false)
			}
		case now := <-flushTick.C:
			for id, p := range pending {
				if now.Sub(p.lastAt) < watchQuiet && now.Sub(p.firstAt) < watchMaxWait {
					continue
				}
				delete(pending, id)
				s.flushWatchBatch(ctx, p)
			}
		}
	}
}

func (s *Server) flushWatchBatch(ctx context.Context, p *watchPending) {
	if !p.fullScan && len(p.rels) > 0 && len(p.rels) <= watchBatchFast {
		root, err := os.OpenRoot(p.lib.Path)
		if err != nil {
			return // offline disk
		}
		needFull := false
		for rel := range p.rels {
			info, err := root.Lstat(rel)
			if err != nil || !info.Mode().IsRegular() {
				needFull = true
				continue
			}
			s.indexPaths(ctx, root, p.lib.ID, rel)
			if p.lib.Photos || isAudio(rel) {
				if err := s.trackFile(ctx, p.lib.ID, rel, info); err != nil && ctx.Err() == nil {
					log.Printf("watch track %s/%s: %v", p.lib.Name, rel, err)
				}
			}
		}
		root.Close()
		if !needFull {
			return
		}
	}
	if err := s.reindex(ctx, p.lib); err != nil && ctx.Err() == nil {
		log.Printf("watch reindex %s: %v", p.lib.Name, err)
	}
	if err := s.enqueue(ctx, "scan_library", map[string]string{"library": p.lib.ID}); err != nil && ctx.Err() == nil {
		log.Printf("watch scan %s: %v", p.lib.Name, err)
	}
}

// relUnderRoot returns the slash-separated path of p relative to root, or false if outside root.
func relUnderRoot(root, p string) (string, bool) {
	rel, err := filepath.Rel(root, p)
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", false
	}
	return filepath.ToSlash(rel), true
}

// hasIgnoredComponent reports whether any segment of a slash-separated relative path belongs to Neko or OS system dirs.
func hasIgnoredComponent(rel string) bool {
	for _, seg := range strings.Split(path.Clean(rel), "/") {
		if seg == "" || seg == "." {
			continue
		}
		if skipDir(seg) {
			return true
		}
	}
	return false
}
