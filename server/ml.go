package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"log"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
)

// Machine learning runs in a separate service (ml/, NEKO_ML_URL) so nekod stays a small Go binary.
// It returns a CLIP embedding (for "search by what's in the photo") and face embeddings (for people).
// Vectors come back L2-normalised, so cosine similarity is a dot product.

type mlFace struct {
	Box       []float32 `json:"box"` // x, y, w, h as fractions of the image
	Score     float32   `json:"score"`
	Embedding []float32 `json:"embedding"`
}

type mlResult struct {
	Clip  []float32 `json:"clip"`
	Faces []mlFace  `json:"faces"`
}

var mlClient = &http.Client{Timeout: 2 * time.Minute}

func (s *Server) mlPost(ctx context.Context, path, contentType string, body []byte, out any) error {
	req, err := http.NewRequestWithContext(ctx, "POST", s.cfg.MLURL+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", contentType)
	resp, err := mlClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("ml %s: %s", path, resp.Status)
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

func dot(a, b []float32) float32 {
	var s float32
	for i := range min(len(a), len(b)) {
		s += a[i] * b[i]
	}
	return s
}

// Faces closer than this (cosine, SFace embeddings) are the same person.
const sameFace = 0.42

// faceIndex keeps every clustered face embedding in memory for assignment.
// shortcut: one process assigns faces at a time (mutex); with several worker processes two of them may
// start separate people for the same new face. Merge fixes it; move clustering into one job kind if it matters.
var faceIndex struct {
	sync.Mutex
	loaded bool
	emb    [][]float32
	person []string
}

func (s *Server) loadFaceIndex(ctx context.Context) error {
	if faceIndex.loaded {
		return nil
	}
	rows, err := s.db.Query(ctx, `SELECT embedding, person_id::text FROM faces WHERE person_id IS NOT NULL`)
	if err != nil {
		return err
	}
	defer rows.Close()
	faceIndex.emb, faceIndex.person = nil, nil
	for rows.Next() {
		var e []float32
		var p string
		if err := rows.Scan(&e, &p); err != nil {
			return err
		}
		faceIndex.emb = append(faceIndex.emb, e)
		faceIndex.person = append(faceIndex.person, p)
	}
	faceIndex.loaded = true
	return rows.Err()
}

func resetFaceIndex() {
	faceIndex.Lock()
	faceIndex.loaded = false
	faceIndex.Unlock()
}

func (s *Server) jobML(ctx context.Context, assetID string) error {
	if s.cfg.MLURL == "" {
		return nil
	}
	img, err := os.ReadFile(s.thumbPath(assetID))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	var res mlResult
	if err := s.mlPost(ctx, "/analyze", "image/jpeg", img, &res); err != nil {
		return err
	}
	faceIndex.Lock()
	defer faceIndex.Unlock()
	if err := s.loadFaceIndex(ctx); err != nil {
		return err
	}
	tx, err := s.db.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `DELETE FROM faces WHERE asset_id=$1`, assetID); err != nil {
		return err
	}
	var added [][]float32
	var addedPerson []string
	for _, f := range res.Faces {
		if len(f.Embedding) == 0 || len(f.Box) != 4 {
			continue
		}
		person, best := "", float32(sameFace)
		for i, e := range faceIndex.emb {
			if d := dot(e, f.Embedding); d > best {
				person, best = faceIndex.person[i], d
			}
		}
		for i, e := range added { // two faces of one new person in the same photo is rare; still match them
			if d := dot(e, f.Embedding); d > best {
				person, best = addedPerson[i], d
			}
		}
		if person == "" {
			if err := tx.QueryRow(ctx, `INSERT INTO people DEFAULT VALUES RETURNING id`).Scan(&person); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(ctx, `INSERT INTO faces (asset_id, person_id, box, embedding) VALUES ($1,$2,$3,$4)`, assetID, person, f.Box, f.Embedding); err != nil {
			return err
		}
		added, addedPerson = append(added, f.Embedding), append(addedPerson, person)
	}
	if _, err := tx.Exec(ctx, `UPDATE assets SET clip=$2, ml_done=true WHERE id=$1`, assetID, res.Clip); err != nil {
		return err
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	faceIndex.emb = append(faceIndex.emb, added...)
	faceIndex.person = append(faceIndex.person, addedPerson...)
	clipCache.Lock()
	clipCache.at = time.Time{} // new vectors: reload on the next search
	clipCache.Unlock()
	return nil
}

// ---- search ----

var clipCache struct {
	sync.Mutex
	at   time.Time
	ids  []string
	vecs [][]float32
}

// smartSearch matches file/folder names, place names and people's names, then (with the ML service)
// photos whose content matches the words, e.g. 「海邊」「貓」「生日蛋糕」.
func (s *Server) smartSearch(w http.ResponseWriter, r *http.Request) error {
	ctx := r.Context()
	text := strings.TrimSpace(r.URL.Query().Get("q"))
	if text == "" {
		writeJSON(w, 200, map[string]any{"assets": []Asset{}, "smart": false})
		return nil
	}
	like := "%" + likeEscape.Replace(text) + "%"
	see := canSee(r, "a.library_id")
	rows, err := s.db.Query(ctx, `SELECT `+assetCols+` FROM assets a WHERE NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND `+see+` AND (
			a.rel_path ILIKE $1 ESCAPE '\' OR a.place ILIKE $1 ESCAPE '\' OR EXISTS (SELECT 1 FROM faces f JOIN people p ON p.id = f.person_id
			WHERE f.asset_id = a.id AND p.name <> '' AND p.name ILIKE $1 ESCAPE '\'))
		ORDER BY coalesce(a.taken_at, a.mtime) DESC LIMIT 500`, like)
	if err != nil {
		return err
	}
	out, err := scanAssets(rows)
	if err != nil {
		return err
	}
	smart := false
	if s.cfg.MLURL != "" {
		ids, err := s.clipMatches(ctx, text)
		if err != nil {
			log.Printf("smart search: %v", err)
		} else if len(ids) > 0 {
			smart = true
			seen := map[string]bool{}
			for _, a := range out {
				seen[a.ID] = true
			}
			var want []string
			for _, id := range ids {
				if !seen[id] {
					want = append(want, id)
				}
			}
			rows, err := s.db.Query(ctx, `SELECT `+assetCols+` FROM assets a WHERE a.id::text = ANY($1) AND NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND `+see, want)
			if err != nil {
				return err
			}
			hits, err := scanAssets(rows)
			if err != nil {
				return err
			}
			rank := map[string]int{}
			for i, id := range want {
				rank[id] = i
			}
			sort.Slice(hits, func(i, j int) bool { return rank[hits[i].ID] < rank[hits[j].ID] })
			out = append(out, hits...)
		}
	}
	writeJSON(w, 200, map[string]any{"assets": out, "smart": smart})
	return nil
}

// clipMatches returns asset ids ranked by how well their content matches the text.
func (s *Server) clipMatches(ctx context.Context, text string) ([]string, error) {
	body, _ := json.Marshal(map[string]string{"text": text})
	var res mlResult
	if err := s.mlPost(ctx, "/text", "application/json", body, &res); err != nil {
		return nil, err
	}
	clipCache.Lock()
	defer clipCache.Unlock()
	if time.Since(clipCache.at) > time.Minute {
		rows, err := s.db.Query(ctx, `SELECT id::text, clip FROM assets WHERE clip IS NOT NULL AND NOT missing AND NOT hidden AND deleted_at IS NULL`)
		if err != nil {
			return nil, err
		}
		clipCache.ids, clipCache.vecs = nil, nil
		for rows.Next() {
			var id string
			var v []float32
			if err := rows.Scan(&id, &v); err != nil {
				rows.Close()
				return nil, err
			}
			clipCache.ids = append(clipCache.ids, id)
			clipCache.vecs = append(clipCache.vecs, v)
		}
		rows.Close()
		clipCache.at = time.Now()
	}
	type hit struct {
		id    string
		score float32
	}
	hits := make([]hit, len(clipCache.ids))
	for i, v := range clipCache.vecs {
		hits[i] = hit{clipCache.ids[i], dot(v, res.Clip)}
	}
	sort.Slice(hits, func(i, j int) bool { return hits[i].score > hits[j].score })
	if len(hits) == 0 {
		return nil, nil
	}
	scores := make([]float32, len(hits))
	for i, h := range hits {
		scores[i] = h.score
	}
	floor := clipFloor(scores)
	var ids []string
	for _, h := range hits {
		if h.score < floor || len(ids) == 300 {
			break
		}
		ids = append(ids, h.id)
	}
	return ids, nil
}

// clipFloor picks the cutoff for scores sorted best first. CLIP scores are relative and the multilingual
// text model scores Chinese ~0.01 lower than English, so a fixed floor dropped correct zh results
// (「食物」 tops at 0.249). Measured on ~300 photos: unrelated photos sit at the median (~0.18–0.20), true
// matches ≥ median+0.05. Small libraries have no meaningful median, so they keep the fixed floor.
func clipFloor(sorted []float32) float32 {
	base := float32(0.25)
	if len(sorted) >= 20 {
		base = sorted[len(sorted)/2] + 0.045
	}
	return max(base, sorted[0]-0.04)
}

// ---- people ----

type person struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Count  int    `json:"count"`
	Hidden bool   `json:"hidden"`
}

// peopleSQL selects people seen in at least two of the user's photos (or named), named first,
// then most photos. Only photos the user can see count, so nobody learns of faces elsewhere.
func peopleSQL(r *http.Request) string {
	return `SELECT p.id, p.name, count(DISTINCT f.asset_id) AS n, p.hidden FROM people p
	JOIN faces f ON f.person_id = p.id JOIN assets a ON a.id = f.asset_id AND NOT a.missing AND a.deleted_at IS NULL AND ` + canSee(r, "a.library_id") + `
	GROUP BY p.id HAVING count(DISTINCT f.asset_id) >= 2 OR p.name <> ''
	ORDER BY p.name = '', count(DISTINCT f.asset_id) DESC, p.created_at`
}

// seesPerson limits a people row to someone with at least one of the person's photos in view;
// people are shared across libraries, so renaming or merging needs that much access.
func seesPerson(r *http.Request, col string) string {
	if userOf(r).IsAdmin {
		return "TRUE"
	}
	return `EXISTS (SELECT 1 FROM faces f JOIN assets a ON a.id = f.asset_id WHERE f.person_id = ` + col + ` AND ` + canSee(r, "a.library_id") + `)`
}

func (s *Server) listPeople(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), peopleSQL(r))
	if err != nil {
		return err
	}
	list, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (person, error) {
		var p person
		return p, r.Scan(&p.ID, &p.Name, &p.Count, &p.Hidden)
	})
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"people": list, "enabled": s.cfg.MLURL != ""})
	return nil
}

// getPerson sums up one person for their page: photos in view, since when, and who they appear with most.
// Someone with none of their photos in view is not found, as in seesPerson.
func (s *Server) getPerson(w http.ResponseWriter, r *http.Request) error {
	ctx := r.Context()
	live := `NOT a.missing AND NOT a.hidden AND a.deleted_at IS NULL AND ` + canSee(r, "a.library_id")
	var p struct {
		person
		Since *time.Time `json:"since"`
		With  []person   `json:"with"` // most photos together first; count = photos together
	}
	err := s.db.QueryRow(ctx, `SELECT p.id::text, p.name, p.hidden, count(DISTINCT a.id), min(coalesce(a.taken_at, a.mtime))
		FROM people p JOIN faces f ON f.person_id = p.id JOIN assets a ON a.id = f.asset_id AND `+live+`
		WHERE p.id::text = $1 GROUP BY p.id`, r.PathValue("id")).Scan(&p.ID, &p.Name, &p.Hidden, &p.Count, &p.Since)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到這個人")
	} else if err != nil {
		return err
	}
	rows, err := s.db.Query(ctx, `SELECT q.id::text, q.name, count(DISTINCT a.id), q.hidden FROM faces f
		JOIN faces g ON g.asset_id = f.asset_id AND g.person_id <> f.person_id JOIN people q ON q.id = g.person_id
		JOIN assets a ON a.id = f.asset_id AND `+live+`
		WHERE f.person_id = $1 AND NOT q.hidden GROUP BY q.id ORDER BY 3 DESC, q.name = '', q.name LIMIT 5`, p.ID)
	if err != nil {
		return err
	}
	if p.With, err = pgx.CollectRows(rows, func(row pgx.CollectableRow) (person, error) {
		var q person
		return q, row.Scan(&q.ID, &q.Name, &q.Count, &q.Hidden)
	}); err != nil {
		return err
	}
	writeJSON(w, 200, p)
	return nil
}

// assignFace tags one face: it is person {person}, or a new person called {name} (the viewer's 「標記」).
func (s *Server) assignFace(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Person, Name string }
	if err := decode(r, &in); err != nil {
		return err
	}
	ctx := r.Context()
	var face string
	if err := s.db.QueryRow(ctx, `SELECT f.id FROM faces f JOIN assets a ON a.id = f.asset_id
		WHERE f.id::text = $1 AND `+canSee(r, "a.library_id"), r.PathValue("id")).Scan(&face); err != nil {
		return errNotFound("找不到這張臉")
	}
	target := in.Person
	if target != "" {
		if err := s.db.QueryRow(ctx, `SELECT p.id::text FROM people p WHERE p.id::text = $1 AND `+seesPerson(r, "p.id"), target).Scan(&target); err != nil {
			return errNotFound("找不到這個人")
		}
	} else {
		name := strings.TrimSpace(in.Name)
		if name == "" || len(name) > 100 {
			return errBad("請輸入 1 到 100 個字元的名字")
		}
		if err := s.db.QueryRow(ctx, `INSERT INTO people (name) VALUES ($1) RETURNING id::text`, name).Scan(&target); err != nil {
			return err
		}
	}
	if _, err := s.db.Exec(ctx, `UPDATE faces SET person_id = $2 WHERE id = $1`, face, target); err != nil {
		return err
	}
	resetFaceIndex()
	writeJSON(w, 200, map[string]string{"person": target})
	return nil
}

func (s *Server) updatePerson(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Name   *string
		Hidden *bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Name != nil {
		n := strings.TrimSpace(*in.Name)
		if len(n) > 100 {
			return errBad("名字太長")
		}
		in.Name = &n
	}
	tag, err := s.db.Exec(r.Context(), `UPDATE people p SET name=coalesce($2, name), hidden=coalesce($3, hidden) WHERE id::text=$1 AND `+seesPerson(r, "p.id"), r.PathValue("id"), in.Name, in.Hidden)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個人")
	}
	w.WriteHeader(204)
	return nil
}

// mergePerson moves every face of {id} to {into}: "these are the same person".
func (s *Server) mergePerson(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Into string }
	if err := decode(r, &in); err != nil {
		return err
	}
	id := r.PathValue("id")
	if in.Into == "" || in.Into == id {
		return errBad("請選擇要合併到的人")
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		return err
	}
	defer tx.Rollback(r.Context())
	var into string
	var ok bool
	if err := tx.QueryRow(r.Context(), `SELECT p.id, EXISTS (SELECT 1 FROM people q WHERE q.id::text=$2 AND `+seesPerson(r, "q.id")+`)
		FROM people p WHERE p.id::text=$1 AND `+seesPerson(r, "p.id"), in.Into, id).Scan(&into, &ok); err != nil || !ok {
		return errNotFound("找不到要合併到的人")
	}
	if _, err := tx.Exec(r.Context(), `UPDATE faces SET person_id=$2 WHERE person_id::text=$1`, id, into); err != nil {
		return err
	}
	// Keep a name if only the merged-away person had one.
	if _, err := tx.Exec(r.Context(), `UPDATE people SET name=(SELECT name FROM people WHERE id::text=$1) WHERE id=$2 AND name=''`, id, into); err != nil {
		return err
	}
	if _, err := tx.Exec(r.Context(), `DELETE FROM people WHERE id::text=$1`, id); err != nil {
		return err
	}
	if err := tx.Commit(r.Context()); err != nil {
		return err
	}
	resetFaceIndex()
	w.WriteHeader(204)
	return nil
}

// personFace serves a square crop of the person's largest face, for avatars.
func (s *Server) personFace(w http.ResponseWriter, r *http.Request) error {
	var assetID string
	var box []float32
	err := s.db.QueryRow(r.Context(), `SELECT f.asset_id::text, f.box FROM faces f JOIN assets a ON a.id = f.asset_id
		WHERE f.person_id::text=$1 AND NOT a.missing AND a.deleted_at IS NULL AND `+canSee(r, "a.library_id")+` ORDER BY f.box[3]*f.box[4] DESC LIMIT 1`, r.PathValue("id")).Scan(&assetID, &box)
	if err != nil {
		return err
	}
	f, err := os.Open(s.thumbPath(assetID))
	if err != nil {
		return err
	}
	defer f.Close()
	img, err := jpeg.Decode(f)
	if err != nil {
		return err
	}
	b := img.Bounds()
	W, H := float32(b.Dx()), float32(b.Dy())
	cx, cy := (box[0]+box[2]/2)*W, (box[1]+box[3]/2)*H
	side := max(box[2]*W, box[3]*H) * 1.6
	rect := image.Rect(int(cx-side/2), int(cy-side/2), int(cx+side/2), int(cy+side/2)).Intersect(b)
	sub, ok := img.(interface {
		SubImage(image.Rectangle) image.Image
	})
	if !ok {
		return errors.New("cannot crop")
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "private, max-age=3600")
	return jpeg.Encode(w, sub.SubImage(rect), &jpeg.Options{Quality: 85})
}
