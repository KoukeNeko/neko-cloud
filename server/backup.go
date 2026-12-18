package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
)

// Backup devices: every phone or PC that backs up registers here with its own settings, and
// uploads through backupUpload, so Android, Windows and any later client store files the same way:
//
//	<library>/<folder>/[yyyy/MM/]<name>
//
// folder defaults to 手機備份/<device> (phones) or 電腦備份/<device> (computers). With rename on,
// photos and videos are named IMG_yyyyMMdd_HHmmss.<ext> after their capture time; IMG_ for videos
// too, so an iPhone Live Photo's still and video keep the same stem and stay paired.

type BackupDevice struct {
	ID            string     `json:"id"`
	Name          string     `json:"name"`
	Platform      string     `json:"platform"`
	Library       *string    `json:"library"`
	Folder        string     `json:"folder"` // "" = default
	DefaultFolder string     `json:"defaultFolder"`
	ByMonth       bool       `json:"byMonth"`
	Rename        bool       `json:"rename"`
	LastSeen      *time.Time `json:"lastSeen"`
	Items         int        `json:"items"`
}

const deviceCols = `d.id::text, d.name, d.platform, d.library_id::text, d.folder, d.by_month, d.rename, d.last_seen,
	(SELECT count(*) FROM backup_items i WHERE i.device_id = d.id)`

func scanDevice(row pgx.Row) (BackupDevice, error) {
	var d BackupDevice
	err := row.Scan(&d.ID, &d.Name, &d.Platform, &d.Library, &d.Folder, &d.ByMonth, &d.Rename, &d.LastSeen, &d.Items)
	d.DefaultFolder = defaultBackupFolder(d.Platform, d.Name)
	return d, err
}

func defaultBackupFolder(platform, name string) string {
	if platform == "android" || platform == "ios" {
		return "手機備份/" + name
	}
	return "電腦備份/" + name
}

// folder is the device's folder inside the library, with the default filled in.
func (d BackupDevice) folder() string {
	if d.Folder == "" {
		return d.DefaultFolder
	}
	return d.Folder
}

// backupPath applies the device's rule to one file. name may hold subfolders (a PC backing up a
// folder tree); they are kept unless year/month folders replace them.
func backupPath(d BackupDevice, name string, taken time.Time) string {
	name = cleanRel(name)
	dir := d.folder()
	if sub := path.Dir(name); sub != "." && !d.ByMonth {
		dir = path.Join(dir, sub)
	}
	if d.ByMonth {
		dir = path.Join(dir, taken.Format("2006"), taken.Format("01"))
	}
	base := path.Base(name)
	if d.Rename && mediaKind(base) != "" {
		base = "IMG_" + taken.Format("20060102_150405") + strings.ToLower(path.Ext(base))
	}
	return cleanRel(path.Join(dir, base))
}

// withSuffix turns a/b.jpg into a/b_1.jpg, a/b_2.jpg… for name clashes.
func withSuffix(p string, n int) string {
	ext := path.Ext(p)
	return fmt.Sprintf("%s_%d%s", strings.TrimSuffix(p, ext), n, ext)
}

func validDeviceName(n string) error {
	if n == "" || len([]rune(n)) > 64 || strings.ContainsAny(n, `/\:*?"<>|`) || strings.HasPrefix(n, ".") {
		return errBad("裝置名稱需為 1 到 64 個字，不能有 / \\ : * ? \" < > | 或以 . 開頭")
	}
	return nil
}

func (s *Server) listDevices(w http.ResponseWriter, r *http.Request) error {
	rows, err := s.db.Query(r.Context(), `SELECT `+deviceCols+` FROM backup_devices d WHERE d.user_id=$1 ORDER BY d.last_seen DESC NULLS LAST, d.name`, userOf(r).ID)
	if err != nil {
		return err
	}
	out, err := pgx.CollectRows(rows, func(r pgx.CollectableRow) (BackupDevice, error) { return scanDevice(r) })
	if err != nil {
		return err
	}
	writeJSON(w, 200, out)
	return nil
}

// device loads one of the signed-in user's devices.
func (s *Server) device(r *http.Request) (BackupDevice, error) {
	d, err := scanDevice(s.db.QueryRow(r.Context(), `SELECT `+deviceCols+` FROM backup_devices d WHERE d.id::text=$1 AND d.user_id=$2`, r.PathValue("id"), userOf(r).ID))
	if errors.Is(err, pgx.ErrNoRows) {
		return d, errNotFound("找不到這個備份裝置")
	}
	return d, err
}

func (s *Server) getDevice(w http.ResponseWriter, r *http.Request) error {
	d, err := s.device(r)
	if err != nil {
		return err
	}
	writeJSON(w, 200, d)
	return nil
}

// putDevice registers a device or updates its settings. Settings change where new files go;
// files already backed up stay where they are.
func (s *Server) putDevice(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Name, Platform, Library, Folder string
		ByMonth, Rename                 bool
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	in.Name = strings.TrimSpace(in.Name)
	if err := validDeviceName(in.Name); err != nil {
		return err
	}
	if len(in.Platform) > 16 {
		return errBad("平台名稱太長")
	}
	if in.Folder = strings.TrimSpace(in.Folder); in.Folder != "" {
		if in.Folder = cleanRel(in.Folder); in.Folder == "." || strings.HasPrefix(in.Folder, ".neko") {
			return errBad("這個資料夾不能用來備份")
		}
	}
	var lib *string
	if in.Library != "" {
		root, _, _, err := s.open(r, in.Library, "") // backups write, so this needs edit access
		if err != nil {
			return err
		}
		root.Close()
		lib = &in.Library
	}
	id, uid := r.PathValue("id"), userOf(r).ID
	tag, err := s.db.Exec(r.Context(), `INSERT INTO backup_devices (id, user_id, name, platform, library_id, folder, by_month, rename, last_seen)
		VALUES ($1::uuid, $2, $3, $4, $5::uuid, $6, $7, $8, now())
		ON CONFLICT (id) DO UPDATE SET name=$3, platform=$4, library_id=$5::uuid, folder=$6, by_month=$7, rename=$8, last_seen=now()
		WHERE backup_devices.user_id=$2`, id, uid, in.Name, in.Platform, lib, in.Folder, in.ByMonth, in.Rename)
	if err != nil {
		if strings.Contains(err.Error(), "uuid") {
			return errBad("裝置 ID 格式錯誤")
		}
		return err
	}
	if tag.RowsAffected() == 0 { // the ID belongs to another user
		return httpError{403, "這個裝置屬於其他帳號"}
	}
	return s.getDevice(w, r)
}

// deleteDevice forgets a device and its upload history. Its files stay on the NAS.
func (s *Server) deleteDevice(w http.ResponseWriter, r *http.Request) error {
	if _, err := s.db.Exec(r.Context(), `DELETE FROM backup_devices WHERE id::text=$1 AND user_id=$2`, r.PathValue("id"), userOf(r).ID); err != nil {
		return err
	}
	w.WriteHeader(204)
	return nil
}

// checkBackup checks receipts against the NAS. Clients about to delete local originals
// request verification, which reads the stored bytes and compares them with the local digest.
func (s *Server) checkBackup(w http.ResponseWriter, r *http.Request) error {
	d, err := s.device(r)
	if err != nil {
		return err
	}
	var in struct {
		Verify bool
		Items  []struct {
			Source string `json:"source"`
			Size   int64  `json:"size"`
			SHA256 string `json:"sha256"`
		}
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	if len(in.Items) > 5000 {
		return errBad("一次最多檢查 5000 個檔案")
	}
	if in.Verify && len(in.Items) > 25 {
		return errBad("一次最多驗證 25 個檔案")
	}
	src, size := make([]string, len(in.Items)), make([]int64, len(in.Items))
	for i, it := range in.Items {
		src[i], size[i] = it.Source, it.Size
		if it.SHA256 != "" || in.Verify {
			digest, err := hex.DecodeString(it.SHA256)
			if err != nil || len(digest) != sha256.Size {
				return errBad("檔案的 SHA-256 格式錯誤")
			}
			in.Items[i].SHA256 = strings.ToLower(it.SHA256)
		}
	}
	rows, err := s.db.Query(r.Context(), `SELECT t.n, l.id::text, l.path, i.path, coalesce(i.sha256, ''), coalesce(a.id::text, '')
		FROM unnest($2::text[], $3::bigint[]) WITH ORDINALITY AS t(source, size, n)
		JOIN backup_items i ON i.device_id=$1::uuid AND i.source=t.source AND i.size=t.size
		JOIN libraries l ON l.id=coalesce(i.library_id, $4::uuid)
		LEFT JOIN assets a ON a.library_id=l.id AND a.rel_path=i.path AND a.deleted_at IS NULL
		WHERE `+canSee(r, "l.id"), d.ID, src, size, d.Library)
	if err != nil {
		return err
	}
	type receipt struct {
		n                                  int64
		library, root, path, digest, asset string
	}
	have, err := pgx.CollectRows(rows, func(row pgx.CollectableRow) (receipt, error) {
		var v receipt
		err := row.Scan(&v.n, &v.library, &v.root, &v.path, &v.digest, &v.asset)
		return v, err
	})
	if err != nil {
		return err
	}
	roots := make(map[string]*os.Root)
	defer func() {
		for _, root := range roots {
			if root != nil {
				root.Close()
			}
		}
	}()
	done, assets := make([]bool, len(in.Items)), make([]string, len(in.Items))
	for _, v := range have {
		if err := r.Context().Err(); err != nil {
			return err
		}
		i := v.n - 1
		want := in.Items[i].SHA256
		if want != "" && !in.Verify && v.digest != want {
			continue
		}
		root, opened := roots[v.library]
		if !opened {
			root, _ = os.OpenRoot(v.root)
			roots[v.library] = root
		}
		if root == nil {
			continue
		}
		info, err := root.Stat(v.path)
		if err != nil || !info.Mode().IsRegular() || info.Size() != size[i] {
			continue
		}
		if in.Verify {
			if got, err := hashFileContext(r.Context(), root, v.path); err != nil || got != want {
				continue
			}
		}
		done[i], assets[i] = true, v.asset
	}
	writeJSON(w, 200, map[string]any{"done": done, "assets": assets, "contentChecked": true, "verified": in.Verify})
	return nil
}

// backupUpload stores one file by the device's rule.
//
//	PUT /api/backup/devices/{id}/upload?source=<client id for the file>&name=<file name or relative path>
//	X-Taken: capture time as RFC 3339 with the device's offset (used when the file has no EXIF date)
//	X-Mtime: modification time in Unix ms (kept on the stored file; the date fallback when X-Taken is absent)
//
// The file is never overwritten: if the target exists with the same content it counts as already
// backed up, otherwise the new file gets a _1, _2… suffix.
func (s *Server) backupUpload(w http.ResponseWriter, r *http.Request) error {
	d, err := s.device(r)
	if err != nil {
		return err
	}
	if d.Library == nil {
		return errBad("這個裝置還沒選擇要備份到哪個儲存空間")
	}
	q := r.URL.Query()
	source, name := q.Get("source"), q.Get("name")
	if source == "" || name == "" || cleanRel(name) == "." {
		return errBad("需要 source 和 name")
	}
	root, lib, _, err := s.open(r, *d.Library, "")
	if err != nil {
		return err
	}
	defer root.Close()
	body, size, done, err := s.uploadBody(r)
	if err != nil {
		return err
	}
	defer done()

	b := make([]byte, 6)
	rand.Read(b)
	tmp := ".neko-part-" + hex.EncodeToString(b) + strings.ToLower(path.Ext(name)) // ext lets exifBlock pick the container
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	hash := sha256.New()
	n, err := io.Copy(io.MultiWriter(f, hash), body)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && size >= 0 && n != size {
		err = errBad("上傳中斷，檔案不完整")
	}
	if err != nil {
		return err
	}
	digest := hex.EncodeToString(hash.Sum(nil))

	// Capture time: the file's own EXIF (wall clock where it was taken), then the client's,
	// then the file's modification time in the NAS's time zone, then now.
	taken := time.Now()
	if ms, err := strconv.ParseInt(r.Header.Get("X-Mtime"), 10, 64); err == nil && ms > 0 {
		taken = time.UnixMilli(ms).Local()
		root.Chtimes(tmp, taken, taken)
	}
	if t, err := time.Parse(time.RFC3339, r.Header.Get("X-Taken")); err == nil {
		taken = t
	}
	var pr probeResult
	readExif(root, tmp, &pr)
	if pr.taken != nil && pr.taken.Year() > 1970 {
		taken = *pr.taken
	}

	want := backupPath(d, name, taken)
	rel, skipped := want, false
	// The same bytes anywhere in this library (another app's backup, a copy made by hand) count as sent,
	// whatever their name or folder. Photos not hashed yet fall through to the same-name check below.
	var same string
	err = s.db.QueryRow(r.Context(), `SELECT rel_path FROM assets WHERE library_id=$1 AND sha256=$2 AND NOT missing AND deleted_at IS NULL
		ORDER BY rel_path LIMIT 1`, lib.ID, digest).Scan(&same)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if same != "" {
		info, err := root.Stat(same)
		skipped = err == nil && info.Mode().IsRegular() && info.Size() == n
	}
	if skipped {
		rel = same
	} else if err := root.MkdirAll(path.Dir(want), 0o755); err != nil {
		return err
	}
	for i := 1; !skipped; i++ {
		if err := root.Link(tmp, rel); err == nil {
			break
		} else if !errors.Is(err, os.ErrExist) {
			return err
		}
		info, err := root.Stat(rel)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if info != nil && info.Mode().IsRegular() && info.Size() == n {
			existing, err := hashFileContext(r.Context(), root, rel)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
			if existing == digest {
				skipped = true // the same file sent before (or by another app)
				break
			}
		}
		if i > 999 {
			return httpError{409, "同名檔案太多"}
		}
		rel = withSuffix(want, i)
	}
	if !skipped {
		s.indexPaths(r.Context(), root, lib.ID, rel)
		if lib.Photos || isAudio(rel) {
			info, err := root.Stat(rel)
			if err != nil {
				return err
			}
			if err := s.trackFile(r.Context(), lib.ID, rel, info); err != nil {
				return err
			}
		}
	}
	if _, err := s.db.Exec(r.Context(), `INSERT INTO backup_items (device_id, source, size, path, library_id, sha256) VALUES ($1::uuid, $2, $3, $4, $5::uuid, $6)
		ON CONFLICT (device_id, source, size) DO UPDATE SET path=$4, library_id=$5::uuid, sha256=$6, uploaded_at=now()`,
		d.ID, source, n, rel, lib.ID, digest); err != nil {
		return err
	}
	s.db.Exec(r.Context(), `UPDATE backup_devices SET last_seen=now() WHERE id::text=$1`, d.ID)
	code := 201
	if skipped {
		code = 200
	}
	writeJSON(w, code, map[string]any{"path": rel, "skipped": skipped})
	return nil
}
