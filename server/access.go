package main

import (
	"net/http"

	"github.com/jackc/pgx/v5"
)

// Library access management. lib_role (schema.sql) is the rule; these endpoints let a
// library's owner (or an admin) decide who else may view or edit it.

type member struct {
	ID       string `json:"id"`
	Username string `json:"username"`
	CanEdit  bool   `json:"canEdit"`
}

// ownLibrary checks that the signed-in user owns the library in {id} (admins own everything).
func (s *Server) ownLibrary(r *http.Request) (string, error) {
	var id string
	var role *string
	err := s.db.QueryRow(r.Context(), `SELECT id::text, lib_role(id, $2::uuid) FROM libraries WHERE id::text = $1`,
		r.PathValue("id"), userOf(r).ID).Scan(&id, &role)
	switch {
	case err != nil || role == nil:
		return "", errNotFound("找不到這個儲存空間")
	case *role != "owner":
		return "", httpError{403, "只有擁有者可以管理誰能存取這個儲存空間"}
	}
	return id, nil
}

func (s *Server) listMembers(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownLibrary(r)
	if err != nil {
		return err
	}
	var owner *string
	if err := s.db.QueryRow(r.Context(), `SELECT u.username FROM libraries l LEFT JOIN users u ON u.id = l.owner_id WHERE l.id = $1`, id).Scan(&owner); err != nil {
		return err
	}
	rows, err := s.db.Query(r.Context(), `SELECT u.id::text, u.username, m.can_edit FROM library_members m
		JOIN users u ON u.id = m.user_id WHERE m.library_id = $1 ORDER BY u.username`, id)
	if err != nil {
		return err
	}
	list, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (member, error) {
		var m member
		return m, row.Scan(&m.ID, &m.Username, &m.CanEdit)
	})
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"owner": owner, "members": list}) // owner null: admins only
	return nil
}

// putMember adds someone, or changes their access.
func (s *Server) putMember(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownLibrary(r)
	if err != nil {
		return err
	}
	var in struct {
		Username string // as shown by GET /api/users, like album members
		CanEdit  bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if in.Username == userOf(r).Username {
		return errBad("你已經可以存取這個儲存空間")
	}
	tag, err := s.db.Exec(r.Context(), `INSERT INTO library_members (library_id, user_id, can_edit)
		SELECT $1, u.id, $3 FROM users u WHERE u.username = $2
		ON CONFLICT (library_id, user_id) DO UPDATE SET can_edit = excluded.can_edit`, id, in.Username, in.CanEdit)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return errNotFound("找不到這個使用者")
	}
	w.WriteHeader(204)
	return nil
}

func (s *Server) deleteMember(w http.ResponseWriter, r *http.Request) error {
	id, err := s.ownLibrary(r)
	if err != nil {
		return err
	}
	if _, err := s.db.Exec(r.Context(), `DELETE FROM library_members WHERE library_id = $1 AND user_id::text = $2`, id, r.PathValue("user")); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}
