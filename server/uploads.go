package main

import (
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"time"
)

// Cloudflare and similar proxies refuse a request body over 100 MB, so a client splits a larger
// file: every chunk but the last goes to PUT /api/uploads/{id}?offset=<bytes already sent>, and the
// last one goes to the normal upload call with &part=<id>, which reads the staged chunks first.
// The staging lives in the data folder, per user, so a client only ever reaches its own parts.

var partID = regexp.MustCompile(`^[A-Za-z0-9_-]{16,64}$`)

const partMaxAge = 24 * time.Hour // a part left behind by a cut upload is removed after this

func (s *Server) partPath(r *http.Request, id string) (string, error) {
	if !partID.MatchString(id) {
		return "", errBad("分段上傳代碼無效")
	}
	return filepath.Join(s.cfg.DataDir, "uploads", userOf(r).ID, id), nil
}

// putUploadPart appends one chunk. offset must be at most what is already staged: a chunk
// sent again after a cut connection overwrites the partial copy from that point.
func (s *Server) putUploadPart(w http.ResponseWriter, r *http.Request) error {
	p, err := s.partPath(r, r.PathValue("id"))
	if err != nil {
		return err
	}
	offset, err := strconv.ParseInt(r.URL.Query().Get("offset"), 10, 64)
	if err != nil || offset < 0 {
		return errBad("需要 offset")
	}
	if offset == 0 {
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			return err
		}
		removeStaleParts(filepath.Dir(p))
	}
	f, err := os.OpenFile(p, os.O_WRONLY|os.O_CREATE, 0o644)
	if err != nil {
		return err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return err
	}
	if offset > info.Size() {
		return httpError{409, "分段上傳的位置不連續"}
	}
	if err := f.Truncate(offset); err != nil {
		return err
	}
	if _, err := f.Seek(offset, io.SeekStart); err != nil {
		return err
	}
	n, err := io.Copy(f, r.Body)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err == nil && r.ContentLength >= 0 && n != r.ContentLength {
		err = errBad("上傳中斷，檔案不完整")
	}
	if err != nil {
		return err
	}
	writeJSON(w, 200, map[string]any{"size": offset + n})
	return nil
}

func removeStaleParts(dir string) {
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if info, err := e.Info(); err == nil && time.Since(info.ModTime()) > partMaxAge {
			os.Remove(filepath.Join(dir, e.Name()))
		}
	}
}

// uploadBody is the file an upload call carries: the request body, after the chunks staged
// under ?part= when there is one. want is its expected length (-1 when unknown), and done
// removes the staged chunks, which the upload has used up whatever its outcome.
func (s *Server) uploadBody(r *http.Request) (body io.Reader, want int64, done func(), err error) {
	id := r.URL.Query().Get("part")
	if id == "" {
		return r.Body, r.ContentLength, func() {}, nil
	}
	p, err := s.partPath(r, id)
	if err != nil {
		return nil, 0, nil, err
	}
	f, err := os.Open(p)
	if errors.Is(err, os.ErrNotExist) {
		return nil, 0, nil, httpError{409, "分段上傳已過期，請重新上傳"}
	} else if err != nil {
		return nil, 0, nil, err
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, 0, nil, err
	}
	want = -1
	if r.ContentLength >= 0 {
		want = info.Size() + r.ContentLength
	}
	return io.MultiReader(f, r.Body), want, func() { f.Close(); os.Remove(p) }, nil
}
