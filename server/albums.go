package main

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Albums belong to their owner. Members of a shared album can see it and add photos;
// only the owner renames, deletes, removes photos and manages members.

// listAlbums lists the albums a user owns or belongs to, most recently changed first.
func (s *Server) listAlbums(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `
		SELECT al.id, al.name, count(aa.asset_id),
		       (SELECT aa2.asset_id FROM album_assets aa2 JOIN assets a2 ON a2.id = aa2.asset_id
		        WHERE aa2.album_id = al.id AND a2.deleted_at IS NULL ORDER BY aa2.added_at LIMIT 1),
		       u.username, al.owner_id = $1,
		       EXISTS (SELECT 1 FROM album_members m WHERE m.album_id = al.id),
		       greatest(al.created_at, max(aa.added_at)),
		       min(coalesce(a.taken_at, a.mtime)), max(coalesce(a.taken_at, a.mtime)),
		       array(SELECT mu.username FROM album_members m JOIN users mu ON mu.id = m.user_id WHERE m.album_id = al.id ORDER BY mu.username)
		FROM albums al JOIN users u ON u.id = al.owner_id
		LEFT JOIN album_assets aa ON aa.album_id = al.id
		LEFT JOIN assets a ON a.id = aa.asset_id AND a.deleted_at IS NULL
		WHERE al.owner_id = $1 OR EXISTS (SELECT 1 FROM album_members m WHERE m.album_id = al.id AND m.user_id = $1)
		GROUP BY al.id, u.username ORDER BY 8 DESC, al.name`, userOf(r).ID)
	if err != nil {
		return err
	}
	defer rows.Close()
	type album struct {
		ID      string     `json:"id"`
		Name    string     `json:"name"`
		Count   int        `json:"count"`
		Cover   *string    `json:"coverId"`
		Owner   string     `json:"owner"`
		Mine    bool       `json:"mine"`
		Shared  bool       `json:"shared"`
		Updated time.Time  `json:"updatedAt"` // last photo added, or creation
		From    *time.Time `json:"from"`      // when its photos were taken
		To      *time.Time `json:"to"`
		Members []string   `json:"members"` // besides the owner
	}
	out := []album{}
	for rows.Next() {
		var a album
		if err := rows.Scan(&a.ID, &a.Name, &a.Count, &a.Cover, &a.Owner, &a.Mine, &a.Shared, &a.Updated, &a.From, &a.To, &a.Members); err != nil {
			return err
		}
		out = append(out, a)
	}
	writeJSON(w, 200, out)
	return rows.Err()
}

func validAlbumName(name string) (string, error) {
	if name = strings.TrimSpace(name); name == "" || len(name) > 200 {
		return "", errBad("相簿名稱需為 1 到 200 個字元")
	}
	return name, nil
}

func (s *Server) createAlbum(w http.ResponseWriter, r *http.Request) error {
	var in struct{ Name string }
	if err := decode(r, &in); err != nil {
		return err
	}
	name, err := validAlbumName(in.Name)
	if err != nil {
		return err
	}
	var id string
	if err := s.db.QueryRow(r.Context(), `INSERT INTO albums (owner_id, name) VALUES ($1,$2) RETURNING id`, userOf(r).ID, name).Scan(&id); err != nil {
		return err
	}
	writeJSON(w, 201, map[string]string{"id": id, "name": name})
	return nil
}

type albumRef struct {
	ID, Name, Owner string
	Mine            bool
}

// album loads an album the user owns or is a member of. ownerOnly rejects members.
func (s *Server) album(r *http.Request, ownerOnly bool) (albumRef, error) {
	var a albumRef
	err := s.db.QueryRow(r.Context(), `SELECT al.id, al.name, u.username, al.owner_id = $2 FROM albums al JOIN users u ON u.id = al.owner_id
		WHERE al.id::text = $1 AND (al.owner_id = $2 OR EXISTS (SELECT 1 FROM album_members m WHERE m.album_id = al.id AND m.user_id = $2))`,
		r.PathValue("id"), userOf(r).ID).Scan(&a.ID, &a.Name, &a.Owner, &a.Mine)
	if errors.Is(err, pgx.ErrNoRows) {
		return a, errNotFound("找不到這本相簿")
	} else if err != nil {
		return a, err
	}
	if ownerOnly && !a.Mine {
		return a, httpError{403, "只有相簿的建立者可以這樣做"}
	}
	return a, nil
}

func (s *Server) albumMembers(r *http.Request, id string) ([]string, error) {
	rows, err := s.db.Query(r.Context(), `SELECT u.username FROM album_members m JOIN users u ON u.id = m.user_id WHERE m.album_id = $1 ORDER BY u.username`, id)
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}

func (s *Server) getAlbum(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, false)
	if err != nil {
		return err
	}
	rows, err := s.db.Query(r.Context(), `SELECT `+assetCols+` FROM album_assets aa JOIN assets a ON a.id = aa.asset_id
		WHERE aa.album_id = $1 AND NOT a.missing AND a.deleted_at IS NULL ORDER BY coalesce(a.taken_at, a.mtime) DESC`, al.ID)
	if err != nil {
		return err
	}
	assets, err := scanAssets(rows)
	if err != nil {
		return err
	}
	members, err := s.albumMembers(r, al.ID)
	if err != nil {
		return err
	}
	// Who added each photo, for 「mom 加入的 38」; photos added before this was recorded have none.
	rows, err = s.db.Query(r.Context(), `SELECT aa.asset_id::text, u.username FROM album_assets aa JOIN users u ON u.id = aa.added_by WHERE aa.album_id = $1`, al.ID)
	if err != nil {
		return err
	}
	addedBy := map[string]string{}
	for rows.Next() {
		var id, who string
		if err := rows.Scan(&id, &who); err != nil {
			rows.Close()
			return err
		}
		addedBy[id] = who
	}
	rows.Close()
	writeJSON(w, 200, map[string]any{"id": al.ID, "name": al.Name, "owner": al.Owner, "mine": al.Mine, "members": members, "assets": assets, "addedBy": addedBy})
	return nil
}

func (s *Server) renameAlbum(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, true)
	if err != nil {
		return err
	}
	var in struct{ Name string }
	if err := decode(r, &in); err != nil {
		return err
	}
	name, err := validAlbumName(in.Name)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `UPDATE albums SET name=$2 WHERE id=$1`, al.ID, name)
	w.WriteHeader(204)
	return err
}

func (s *Server) deleteAlbum(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, false)
	if err != nil {
		return err
	}
	if !al.Mine { // a member "deleting" a shared album just leaves it
		_, err = s.db.Exec(r.Context(), `DELETE FROM album_members WHERE album_id=$1 AND user_id=$2`, al.ID, userOf(r).ID)
	} else {
		_, err = s.db.Exec(r.Context(), `DELETE FROM albums WHERE id=$1`, al.ID)
	}
	w.WriteHeader(204)
	return err
}

func (s *Server) addAlbumAssets(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, false)
	if err != nil {
		return err
	}
	var in struct{ IDs []string }
	if err := decode(r, &in); err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `INSERT INTO album_assets (album_id, asset_id, added_by)
		SELECT $1, a.id, $3 FROM assets a WHERE a.id::text = ANY($2) AND `+canSee(r, "a.library_id")+` ON CONFLICT DO NOTHING`, al.ID, in.IDs, userOf(r).ID)
	w.WriteHeader(204)
	return err
}

func (s *Server) removeAlbumAsset(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, true)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `DELETE FROM album_assets WHERE album_id=$1 AND asset_id::text=$2`, al.ID, r.PathValue("asset"))
	w.WriteHeader(204)
	return err
}

func (s *Server) addAlbumMember(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, true)
	if err != nil {
		return err
	}
	var in struct{ Username string }
	if err := decode(r, &in); err != nil {
		return err
	}
	tag, err := s.db.Exec(r.Context(), `INSERT INTO album_members (album_id, user_id)
		SELECT $1, u.id FROM users u WHERE u.username = $2 AND u.id <> $3 ON CONFLICT DO NOTHING`, al.ID, in.Username, userOf(r).ID)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		var n int
		s.db.QueryRow(r.Context(), `SELECT count(*) FROM users WHERE username=$1`, in.Username).Scan(&n)
		if n == 0 {
			return errNotFound("沒有這個使用者")
		}
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) removeAlbumMember(w http.ResponseWriter, r *http.Request) error {
	al, err := s.album(r, true)
	if err != nil {
		return err
	}
	_, err = s.db.Exec(r.Context(), `DELETE FROM album_members m USING users u WHERE m.album_id=$1 AND m.user_id=u.id AND u.username=$2`, al.ID, r.PathValue("user"))
	w.WriteHeader(204)
	return err
}

// directory lists the other users' names, for picking album members.
func (s *Server) directory(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT username FROM users WHERE id <> $1 ORDER BY username`, userOf(r).ID)
	if err != nil {
		return err
	}
	names, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		return err
	}
	writeJSON(w, 200, names)
	return nil
}
