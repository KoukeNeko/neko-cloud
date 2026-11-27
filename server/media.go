package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"image/jpeg"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// ---- motion photos and Live Photos ----

// findMotionOffset returns where the MP4 starts inside a Google/Samsung motion photo JPEG, or -1.
// Such files say so in their XMP ("MotionPhoto"/"MicroVideo") and append the clip after the JPEG.
func findMotionOffset(data []byte) int64 {
	head := data[:min(len(data), 256<<10)]
	if !bytes.Contains(head, []byte("MotionPhoto")) && !bytes.Contains(head, []byte("MicroVideo")) {
		return -1
	}
	for from := 0; ; {
		i := bytes.Index(data[from:], []byte("ftyp"))
		if i < 0 {
			return -1
		}
		i += from
		if i >= 4 {
			size := binary.BigEndian.Uint32(data[i-4 : i])
			brand := string(data[i+4 : min(len(data), i+8)])
			if size >= 8 && size < 4096 && (strings.HasPrefix(brand, "mp4") || brand == "isom" || brand == "qt  " || brand == "avc1" || brand == "msnv") {
				return int64(i - 4)
			}
		}
		from = i + 4
	}
}

// pairLivePhoto links an image and a short video with the same name in the same folder
// (an iPhone Live Photo exported as IMG_1234.HEIC + IMG_1234.MOV) and hides the video.
func (s *Server) pairLivePhoto(ctx context.Context, assetID string) error {
	var libID, rel, kind string
	var dur *int
	if err := s.db.QueryRow(ctx, `SELECT library_id, rel_path, kind, duration_ms FROM assets WHERE id=$1`, assetID).Scan(&libID, &rel, &kind, &dur); err != nil {
		return err
	}
	stem := strings.TrimSuffix(rel, path.Ext(rel))
	const sameStem = `library_id=$1 AND NOT missing AND lower(regexp_replace(rel_path, '\.[^./]+$', '')) = lower($2)`
	var imageID, videoID string
	if kind == "video" {
		if dur == nil || *dur > 4000 {
			return nil
		}
		videoID = assetID
		if err := s.db.QueryRow(ctx, `SELECT id FROM assets WHERE `+sameStem+` AND kind='image' LIMIT 1`, libID, stem).Scan(&imageID); err != nil {
			return nil // no partner (yet)
		}
	} else {
		imageID = assetID
		if err := s.db.QueryRow(ctx, `SELECT id FROM assets WHERE `+sameStem+` AND kind='video' AND thumb_ready AND duration_ms <= 4000 LIMIT 1`, libID, stem).Scan(&videoID); err != nil {
			return nil
		}
	}
	if _, err := s.db.Exec(ctx, `UPDATE assets SET live_id=$2 WHERE id=$1`, imageID, videoID); err != nil {
		return err
	}
	_, err := s.db.Exec(ctx, `UPDATE assets SET hidden=true WHERE id=$1`, videoID)
	return err
}

// motion streams the clip of a motion photo or Live Photo.
func (s *Server) motion(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.assetFor(r, r.PathValue("id"), false); err != nil {
		return err
	}
	var libID, rel string
	var off *int64
	var live *string
	err := s.db.QueryRow(r.Context(), `SELECT library_id, rel_path, motion_offset, live_id::text FROM assets WHERE id::text=$1 AND deleted_at IS NULL`,
		r.PathValue("id")).Scan(&libID, &rel, &off, &live)
	if err != nil {
		return err
	}
	if live != nil {
		r.SetPathValue("id", *live)
		return s.original(w, r)
	}
	if off == nil {
		return errNotFound("這張相片沒有動態影像")
	}
	l, err := s.library(r.Context(), libID)
	if err != nil {
		return err
	}
	root, err := os.OpenRoot(l.Path)
	if err != nil {
		return httpError{503, "儲存空間的資料夾無法存取"}
	}
	defer root.Close()
	f, err := root.Open(rel)
	if err != nil {
		return err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return err
	}
	w.Header().Set("Content-Type", "video/mp4")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeContent(w, r, "", st.ModTime(), io.NewSectionReader(f, *off, st.Size()-*off))
	return nil
}

// ---- RAW and HEIC ----

var rawExts = map[string]bool{".dng": true, ".arw": true, ".cr2": true, ".cr3": true, ".nef": true, ".raf": true}

// extractPreview writes the largest JPEG embedded in a RAW file (every camera stores one) to dst.
func extractPreview(src, dst string) error {
	data, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	// Pick the JPEG start whose header declares the most pixels; decoders stop at its EOI, so trailing bytes don't matter.
	best, bestPx := -1, 0
	for from := 0; ; {
		i := bytes.Index(data[from:], []byte{0xFF, 0xD8, 0xFF})
		if i < 0 {
			break
		}
		i += from
		if c, err := jpeg.DecodeConfig(bytes.NewReader(data[i:])); err == nil && c.Width*c.Height > bestPx {
			best, bestPx = i, c.Width*c.Height
		}
		from = i + 3
	}
	if best < 0 || bestPx < 320*240 {
		return fmt.Errorf("no embedded preview")
	}
	return os.WriteFile(dst, data[best:], 0o644)
}

// exifBlock finds a raw "Exif\0\0" block inside a container goexif cannot parse (HEIC, CR3).
func exifBlock(root *os.Root, rel string) []byte {
	f, err := root.Open(rel)
	if err != nil {
		return nil
	}
	defer f.Close()
	head := make([]byte, 512<<10)
	n, _ := io.ReadFull(f, head)
	head = head[:n]
	if i := bytes.Index(head, []byte("Exif\x00\x00")); i >= 0 {
		return head[i+6:]
	}
	return nil
}

// ---- memories ----

type memory struct {
	Kind     string  `json:"kind"` // onthisday | trip
	Title    string  `json:"title"`
	Subtitle string  `json:"subtitle"`
	Assets   []Asset `json:"assets"`
}

// memories returns "N 年前的今天" groups and past trips (days in a row away from the usual place).
func (s *Server) memories(w http.ResponseWriter, r *http.Request) error {
	ctx := r.Context()
	out := []memory{}
	rows, err := s.db.Query(ctx, `SELECT `+assetCols+` FROM assets a
		WHERE NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND `+canSee(r, "a.library_id")+`
		  AND date_part('year', coalesce(a.taken_at, a.mtime)) < date_part('year', now())
		  AND coalesce(a.taken_at, a.mtime) + make_interval(years => (date_part('year', now()) - date_part('year', coalesce(a.taken_at, a.mtime)))::int)
		      BETWEEN now() - interval '3 days' AND now() + interval '3 days'
		ORDER BY coalesce(a.taken_at, a.mtime) DESC`)
	if err != nil {
		return err
	}
	list, err := scanAssets(rows)
	if err != nil {
		return err
	}
	now := time.Now()
	byYear := map[int][]Asset{}
	var years []int
	for _, a := range list {
		y := a.TakenAt.Year()
		if byYear[y] == nil {
			years = append(years, y)
		}
		if len(byYear[y]) < 60 {
			byYear[y] = append(byYear[y], a)
		}
	}
	for _, y := range years {
		as := byYear[y]
		out = append(out, memory{"onthisday", fmt.Sprintf("%d 年前的今天", now.Year()-y), fmt.Sprintf("%d年%d月%d日", y, as[0].TakenAt.Month(), as[0].TakenAt.Day()), as})
	}
	trips, err := s.trips(r)
	if err != nil {
		return err
	}
	out = append(out, trips...)
	writeJSON(w, 200, out)
	return nil
}

// trips finds runs of days whose photos were mostly taken at one place other than the usual one.
// shortcut: reads every placed photo's (id, day, place) per request; cache it once libraries reach ~100k photos.
func (s *Server) trips(r *http.Request) ([]memory, error) {
	ctx := r.Context()
	rows, err := s.db.Query(ctx, `SELECT id::text, coalesce(taken_at, mtime)::date, place FROM assets a
		WHERE place IS NOT NULL AND place <> '' AND NOT missing AND NOT hidden AND deleted_at IS NULL AND `+canSee(r, "a.library_id")+` ORDER BY 2, 1`)
	if err != nil {
		return nil, err
	}
	type row struct {
		id    string
		day   time.Time
		place string
	}
	all, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (row, error) {
		var x row
		return x, r.Scan(&x.id, &x.day, &x.place)
	})
	if err != nil || len(all) == 0 {
		return nil, err
	}
	count := map[string]int{}
	for _, x := range all {
		count[x.place]++
	}
	home := ""
	for p, n := range count {
		if n > count[home] {
			home = p
		}
	}
	// Dominant place per day.
	type day struct {
		d     time.Time
		place string
		ids   []string
	}
	var days []day
	for i := 0; i < len(all); {
		j := i
		cnt := map[string]int{}
		for j < len(all) && all[j].day.Equal(all[i].day) {
			cnt[all[j].place]++
			j++
		}
		best := ""
		for p, n := range cnt {
			if n > cnt[best] {
				best = p
			}
		}
		ids := make([]string, 0, j-i)
		for _, x := range all[i:j] {
			ids = append(ids, x.id)
		}
		days = append(days, day{all[i].day, best, ids})
		i = j
	}
	var out []memory
	for i := 0; i < len(days); {
		j := i + 1
		for j < len(days) && days[j].place == days[i].place && days[j].d.Sub(days[j-1].d) <= 48*time.Hour {
			j++
		}
		var ids []string
		for _, d := range days[i:j] {
			ids = append(ids, d.ids...)
		}
		if days[i].place != home && len(ids) >= 5 {
			first, last := days[i].d, days[j-1].d
			sub := fmt.Sprintf("%d年%d月%d日", first.Year(), first.Month(), first.Day())
			if !last.Equal(first) {
				sub += fmt.Sprintf(" – %d月%d日", last.Month(), last.Day())
			}
			out = append(out, memory{Kind: "trip", Title: days[i].place, Subtitle: sub, Assets: nil})
			out[len(out)-1].Assets = idsPlaceholder(ids)
		}
		i = j
	}
	// Newest trips first, at most 8, then load their photos.
	slices.Reverse(out)
	if len(out) > 8 {
		out = out[:8]
	}
	for i := range out {
		ids := make([]string, len(out[i].Assets))
		for k, a := range out[i].Assets {
			ids[k] = a.ID
		}
		if len(ids) > 80 {
			ids = ids[:80]
		}
		rows, err := s.db.Query(ctx, `SELECT `+assetCols+` FROM assets a WHERE a.id::text = ANY($1) ORDER BY coalesce(a.taken_at, a.mtime)`, ids)
		if err != nil {
			return nil, err
		}
		if out[i].Assets, err = scanAssets(rows); err != nil {
			return nil, err
		}
	}
	return out, nil
}

func idsPlaceholder(ids []string) []Asset {
	out := make([]Asset, len(ids))
	for i, id := range ids {
		out[i].ID = id
	}
	return out
}

// ---- duplicates ----

// duplicates lists groups of photos with identical bytes (same sha256), largest groups first.
func (s *Server) duplicates(w http.ResponseWriter, r *http.Request) error {
	see := canSee(r, "a.library_id") // in both: a pair split across libraries must not show half
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM assets a WHERE a.sha256 IN (
			SELECT sha256 FROM assets a WHERE sha256 IS NOT NULL AND NOT missing AND NOT hidden AND deleted_at IS NULL AND `+see+`
			GROUP BY sha256 HAVING count(*) > 1)
		AND NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND `+see+` ORDER BY a.sha256, a.created_at`)
	if err != nil {
		return err
	}
	list, err := scanAssets(rows)
	if err != nil {
		return err
	}
	groups := [][]Asset{}
	for i := 0; i < len(list); {
		j := i
		for j < len(list) && *list[j].SHA == *list[i].SHA {
			j++
		}
		groups = append(groups, list[i:j])
		i = j
	}
	writeJSON(w, 200, map[string]any{"groups": groups})
	return nil
}

func isRaw(name string) bool { return rawExts[strings.ToLower(filepath.Ext(name))] }
