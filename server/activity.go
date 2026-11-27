package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"path"
	"time"

	"github.com/jackc/pgx/v5"
)

// Files activity (who opened, uploaded, changed or shared what), file owners and sharing one
// item with another user. Activity and owners are bookkeeping: failing to write them is logged,
// never fatal to the change itself.

func (s *Server) filesRoutes(auth, pub func(string, handler)) {
	auth("POST /api/files/opened", s.fileOpened)
	auth("GET /api/files/activity", s.itemActivity)
	auth("GET /api/files/members", s.itemMembers)
	auth("PUT /api/files/members", s.addItemMember)
	auth("DELETE /api/files/members", s.removeItemMember)
	auth("GET /api/files/shared", s.sharedWithMe)
	auth("GET /api/activity", s.activityFeed)
	auth("GET /api/activity/recent", s.recentActivity)
	auth("PUT /api/shares/{token}", s.updateShare)
	pub("POST /api/s/{token}/unlock", s.unlockShare)
}

// logActivity records one action on an item. Actions: open, upload, modify, mkdir, copy, move,
// rename, delete, restore, link, share. detail is the old name or path, or who it was shared with.
func (s *Server) logActivity(ctx context.Context, uid, lib, rel string, dir bool, action, detail string) {
	if _, err := s.db.Exec(ctx, `INSERT INTO file_activity (user_id, library_id, rel_path, dir, action, detail) VALUES ($1,$2,$3,$4,$5,$6)`,
		uid, lib, rel, dir, action, detail); err != nil {
		log.Printf("activity %s %s: %v", action, rel, err)
	}
}

// setOwner records uid as the creator of each path.
func (s *Server) setOwner(ctx context.Context, uid, lib string, rels ...string) {
	if _, err := s.db.Exec(ctx, `INSERT INTO file_owners (library_id, rel_path, user_id) SELECT $1, unnest($2::text[]), $3
		ON CONFLICT (library_id, rel_path) DO UPDATE SET user_id = excluded.user_id, created_at = now()`, lib, rels, uid); err != nil {
		log.Printf("owner %v: %v", rels, err)
	}
}

// itemShared reports whether rel is, or is inside, an item shared with the signed-in user.
func (s *Server) itemShared(r *http.Request, lib, rel string) bool {
	var ok bool
	s.db.QueryRow(r.Context(), `SELECT EXISTS (SELECT 1 FROM item_shares WHERE library_id = $1 AND user_id = $2
		AND ($3 = rel_path OR left($3, length(rel_path) + 1) = rel_path || '/'))`, lib, userOf(r).ID, rel).Scan(&ok)
	return ok
}

// fileOpened records that the user opened (previewed or downloaded) a file. Repeats within a
// few minutes are one visit.
func (s *Server) fileOpened(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.openFor(r, in.Lib, in.Path, false)
	if err != nil {
		return err
	}
	info, err := root.Stat(rel)
	root.Close()
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `INSERT INTO file_activity (user_id, library_id, rel_path, dir, action)
		SELECT $1, $2, $3, $4, 'open' WHERE NOT EXISTS (SELECT 1 FROM file_activity WHERE user_id = $1 AND library_id = $2
		AND rel_path = $3 AND action = 'open' AND at > now() - interval '5 minutes')`, userOf(r).ID, lib.ID, rel, info.IsDir())
	if err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

type activity struct {
	By     string    `json:"by"`
	Mine   bool      `json:"mine"`
	Action string    `json:"action"`
	Detail string    `json:"detail,omitempty"`
	Lib    string    `json:"lib"`
	Path   string    `json:"path"`
	Dir    bool      `json:"dir"`
	At     time.Time `json:"at"`
}

func (s *Server) activities(r *http.Request, where string, args ...any) ([]activity, error) {
	rows, err := s.db.Query(r.Context(), `SELECT u.username, fa.user_id = $1, fa.action, fa.detail, fa.library_id::text, fa.rel_path, fa.dir, fa.at
		FROM file_activity fa JOIN users u ON u.id = fa.user_id WHERE `+where, append([]any{userOf(r).ID}, args...)...)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, func(row pgx.CollectableRow) (activity, error) {
		var a activity
		return a, row.Scan(&a.By, &a.Mine, &a.Action, &a.Detail, &a.Lib, &a.Path, &a.Dir, &a.At)
	})
}

// activityFeed is what happened lately in every library the user can see. Opens are private.
func (s *Server) activityFeed(w http.ResponseWriter, r *http.Request) error {
	out, err := s.activities(r, canSee(r, "fa.library_id")+` AND fa.action <> 'open' ORDER BY fa.at DESC LIMIT 80`)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

// itemActivity is one file's history, or a folder's and everything inside it.
func (s *Server) itemActivity(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	root.Close()
	out, err := s.activities(r, `fa.library_id = $2 AND (fa.rel_path = $3 OR $3 = '.' OR left(fa.rel_path, length($3) + 1) = $3 || '/')
		AND (fa.action <> 'open' OR fa.user_id = $1) ORDER BY fa.at DESC LIMIT 50`, lib.ID, rel)
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

type recentItem struct {
	Entry
	Action string    `json:"action"`
	By     string    `json:"by"`
	Mine   bool      `json:"mine"`
	At     time.Time `json:"at"`
	Opens  int       `json:"opens"` // the user's opens in the last 7 days
}

// recentActivity is 最近: items that still exist, each once with its latest action.
// kind: opened (by me), uploaded (by me), others (changed by someone else), or all of those.
func (s *Server) recentActivity(w http.ResponseWriter, r *http.Request) error {
	const mine = `fa.user_id = $1 AND fa.action IN ('open','upload','modify','mkdir','copy','move','rename','restore')`
	const others = `fa.user_id <> $1 AND fa.action IN ('upload','modify','mkdir','copy','move','rename','restore')`
	filter := map[string]string{
		"opened":   `fa.user_id = $1 AND fa.action = 'open'`,
		"uploaded": `fa.user_id = $1 AND fa.action IN ('upload','copy')`,
		"others":   others,
		"":         "((" + mine + ") OR (" + others + "))",
		"all":      "((" + mine + ") OR (" + others + "))",
	}[r.URL.Query().Get("kind")]
	if filter == "" {
		return errBad("kind 只能是 all、opened、uploaded 或 others")
	}
	rows, err := s.db.Query(r.Context(), `SELECT * FROM (
		SELECT DISTINCT ON (fa.library_id, fa.rel_path) fa.action, u.username, fa.user_id = $1, fa.at,
		       f.library_id::text, f.rel_path, f.name, f.dir, f.size, f.mtime,
		       (SELECT count(*) FROM file_activity x WHERE x.user_id = $1 AND x.action = 'open' AND x.library_id = fa.library_id
		        AND x.rel_path = fa.rel_path AND x.at > now() - interval '7 days')::int
		FROM file_activity fa JOIN users u ON u.id = fa.user_id
		JOIN file_index f ON f.library_id = fa.library_id AND f.rel_path = fa.rel_path COLLATE "C"
		WHERE `+canSee(r, "f.library_id")+` AND `+filter+`
		ORDER BY fa.library_id, fa.rel_path, fa.at DESC) t ORDER BY 4 DESC LIMIT 100`, userOf(r).ID)
	if err != nil {
		return err
	}
	out, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (recentItem, error) {
		var it recentItem
		return it, row.Scan(&it.Action, &it.By, &it.Mine, &it.At, &it.Lib, &it.Path, &it.Name, &it.Dir, &it.Size, &it.Mtime, &it.Opens)
	})
	if err != nil {
		return err
	}
	es := make([]Entry, len(out))
	for i := range out {
		es[i] = out[i].Entry
	}
	if err := s.annotate(r, es); err != nil {
		return err
	}
	for i := range out {
		out[i].Entry = es[i]
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}

// ---- sharing one item with another user ----

// itemMembers is who can see an item: its owner, everyone with access to the library, and the
// people it was shared with one by one.
func (s *Server) itemMembers(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	root.Close()
	e := []Entry{{Lib: lib.ID, Path: rel}}
	if err := s.annotate(r, e); err != nil {
		return err
	}
	type libUser struct {
		Username string `json:"username"`
		CanEdit  bool   `json:"canEdit"`
	}
	rows, err := s.db.Query(r.Context(), `SELECT u.username, m.can_edit FROM library_members m JOIN users u ON u.id = m.user_id
		WHERE m.library_id = $1 ORDER BY u.username`, lib.ID)
	if err != nil {
		return err
	}
	libUsers, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (libUser, error) {
		var u libUser
		return u, row.Scan(&u.Username, &u.CanEdit)
	})
	if err != nil {
		return err
	}
	type itemUser struct {
		ID       string    `json:"id"`
		Username string    `json:"username"`
		By       string    `json:"by"`
		At       time.Time `json:"at"`
	}
	rows, err = s.db.Query(r.Context(), `SELECT u.id::text, u.username, b.username, i.created_at FROM item_shares i
		JOIN users u ON u.id = i.user_id JOIN users b ON b.id = i.shared_by WHERE i.library_id = $1 AND i.rel_path = $2 ORDER BY i.created_at`, lib.ID, rel)
	if err != nil {
		return err
	}
	members, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (itemUser, error) {
		var u itemUser
		return u, row.Scan(&u.ID, &u.Username, &u.By, &u.At)
	})
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"owner": e[0].Owner, "library": lib.Name, "libraryUsers": libUsers, "members": members})
	return nil
}

// addItemMember shares one file or folder read-only with another user. Needs edit access.
func (s *Server) addItemMember(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Lib, Path, Username string }
	if err := decode(r, &in); err != nil {
		return err
	}
	root, lib, rel, err := s.open(r, in.Lib, in.Path)
	if err != nil {
		return err
	}
	info, err := root.Stat(rel)
	root.Close()
	if err != nil {
		return err
	}
	if rel == "." || nekoPath(rel) {
		return errBad("不能分享整個儲存空間或垃圾桶裡的項目，請改用儲存空間的「共用」")
	}
	if in.Username == userOf(r).Username {
		return errBad("你已經可以存取這個項目")
	}
	var uid string
	var role *string
	err = s.db.QueryRow(r.Context(), `SELECT id::text, lib_role($2, id) FROM users WHERE username = $1`, in.Username, lib.ID).Scan(&uid, &role)
	if errors.Is(err, pgx.ErrNoRows) {
		return errNotFound("找不到這個帳號")
	} else if err != nil {
		return err
	}
	if role != nil {
		return httpError{409, in.Username + " 已經可以存取整個「" + lib.Name + "」"}
	}
	if _, err := s.db.Exec(r.Context(), `INSERT INTO item_shares (library_id, rel_path, user_id, shared_by) VALUES ($1,$2,$3,$4)
		ON CONFLICT DO NOTHING`, lib.ID, rel, uid, userOf(r).ID); err != nil {
		return err
	}
	s.logActivity(r.Context(), userOf(r).ID, lib.ID, rel, info.IsDir(), "share", in.Username)
	w.WriteHeader(204)
	return nil
}

func (s *Server) removeItemMember(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return err
	}
	root.Close()
	if _, err := s.db.Exec(r.Context(), `DELETE FROM item_shares WHERE library_id = $1 AND rel_path = $2 AND user_id::text = $3`, lib.ID, rel, q.Get("user")); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

type sharedItem struct {
	Kind    string     `json:"kind"` // library, item or album
	Lib     string     `json:"lib,omitempty"`
	LibName string     `json:"libName,omitempty"`
	Path    string     `json:"path,omitempty"`
	Album   string     `json:"album,omitempty"`
	Name    string     `json:"name"`
	Dir     bool       `json:"dir"`
	Size    int64      `json:"size"`
	Items   *int       `json:"items,omitempty"`
	Mtime   *time.Time `json:"mtime,omitempty"`
	Asset   string     `json:"asset,omitempty"`
	By      string     `json:"by"`
	At      time.Time  `json:"at"`
}

// sharedWithMe is 與我共用: libraries others added the user to, single items shared with them,
// and albums they are a member of. Items that are gone or in the trash are left out.
func (s *Server) sharedWithMe(w http.ResponseWriter, r *http.Request) error {
	uid := userOf(r).ID
	out := []sharedItem{}
	rows, err := s.db.Query(r.Context(), `SELECT l.id::text, l.name, l.path, coalesce(u.username, ''), m.created_at FROM library_members m
		JOIN libraries l ON l.id = m.library_id LEFT JOIN users u ON u.id = l.owner_id WHERE m.user_id = $1
		UNION ALL
		SELECT l.id::text, l.name, l.path, b.username, i.created_at FROM item_shares i
		JOIN libraries l ON l.id = i.library_id JOIN users b ON b.id = i.shared_by WHERE i.user_id = $1 AND lib_role(l.id, $1) IS NULL`, uid)
	if err != nil {
		return err
	}
	type libRow struct {
		id, name, dir, by string
		at                time.Time
	}
	libs, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (libRow, error) {
		var l libRow
		return l, row.Scan(&l.id, &l.name, &l.dir, &l.by, &l.at)
	})
	if err != nil {
		return err
	}
	rows, err = s.db.Query(r.Context(), `SELECT library_id::text, rel_path FROM item_shares WHERE user_id = $1 AND lib_role(library_id, $1) IS NULL`, uid)
	if err != nil {
		return err
	}
	items := map[string][]string{}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var lib, rel string
			if err := rows.Scan(&lib, &rel); err != nil {
				return err
			}
			items[lib] = append(items[lib], rel)
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	seen := map[string]bool{}
	var entries []Entry
	for _, l := range libs {
		root, err := os.OpenRoot(l.dir)
		if err != nil {
			continue // offline disk
		}
		if _, member := items[l.id]; !member && !seen[l.id] {
			info, err := root.Stat(".")
			if err == nil {
				mt := info.ModTime()
				out = append(out, sharedItem{Kind: "library", Lib: l.id, LibName: l.name, Name: l.name, Dir: true, Items: countItems(root, "."), Mtime: &mt, By: l.by, At: l.at})
			}
		} else if !seen[l.id] {
			for _, rel := range items[l.id] {
				info, err := root.Stat(rel)
				if err != nil || nekoPath(rel) {
					continue
				}
				mt := info.ModTime()
				it := sharedItem{Kind: "item", Lib: l.id, LibName: l.name, Path: rel, Name: path.Base(rel), Dir: info.IsDir(), Size: info.Size(), Mtime: &mt, By: l.by, At: l.at}
				if it.Dir {
					it.Items = countItems(root, rel)
				}
				out = append(out, it)
				entries = append(entries, Entry{Lib: l.id, Path: rel})
			}
		}
		seen[l.id] = true
		root.Close()
	}
	// item_shares rows carry their own sharer and date: fill them in per item.
	rows, err = s.db.Query(r.Context(), `SELECT i.library_id::text, i.rel_path, b.username, i.created_at FROM item_shares i
		JOIN users b ON b.id = i.shared_by WHERE i.user_id = $1`, uid)
	if err != nil {
		return err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var lib, rel, by string
			var at time.Time
			if err := rows.Scan(&lib, &rel, &by, &at); err != nil {
				return err
			}
			for i := range out {
				if out[i].Kind == "item" && out[i].Lib == lib && out[i].Path == rel {
					out[i].By, out[i].At = by, at
				}
			}
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	if err := s.annotate(r, entries); err != nil {
		return err
	}
	for _, e := range entries {
		for i := range out {
			if out[i].Kind == "item" && out[i].Lib == e.Lib && out[i].Path == e.Path {
				out[i].Asset = e.Asset
			}
		}
	}
	rows, err = s.db.Query(r.Context(), `SELECT al.id::text, al.name, u.username, m.created_at,
		(SELECT count(*) FROM album_assets aa JOIN assets a ON a.id = aa.asset_id WHERE aa.album_id = al.id AND a.deleted_at IS NULL)::int,
		(SELECT aa.asset_id::text FROM album_assets aa JOIN assets a ON a.id = aa.asset_id WHERE aa.album_id = al.id AND a.deleted_at IS NULL AND a.thumb_ready ORDER BY aa.added_at LIMIT 1)
		FROM album_members m JOIN albums al ON al.id = m.album_id JOIN users u ON u.id = al.owner_id WHERE m.user_id = $1`, uid)
	if err != nil {
		return err
	}
	err = func() error {
		defer rows.Close()
		for rows.Next() {
			var it sharedItem
			var n int
			var cover *string
			if err := rows.Scan(&it.Album, &it.Name, &it.By, &it.At, &n, &cover); err != nil {
				return err
			}
			it.Kind, it.Items = "album", &n
			if cover != nil {
				it.Asset = *cover
			}
			out = append(out, it)
		}
		return rows.Err()
	}()
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"entries": out})
	return nil
}
