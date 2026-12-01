package main

import (
	"archive/tar"
	"archive/zip"
	"compress/bzip2"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"mime"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
)

const (
	maxArchiveEntries      = 5000
	maxArchiveExtractBytes = 100 << 20 // 100 MiB safety cap per extracted entry
)

var (
	previewImageExts = map[string]bool{
		".dng": true, ".arw": true, ".cr2": true, ".cr3": true, ".nef": true, ".raf": true,
		".heic": true, ".heif": true, ".tif": true, ".tiff": true, ".tga": true, ".exr": true,
		".jp2": true, ".jxl": true, ".wbmp": true, ".psd": true,
	}
	transcodeVideoExts = map[string]bool{
		".mkv": true, ".avi": true, ".wmv": true, ".flv": true, ".ts": true, ".mts": true,
		".m2ts": true, ".3gp": true, ".mpg": true, ".mpeg": true, ".vob": true, ".rmvb": true,
	}
	transcodeAudioExts = map[string]bool{
		".wma": true, ".aif": true, ".aiff": true, ".dsf": true, ".ape": true, ".wv": true,
		".mka": true, ".amr": true, ".ra": true, ".ac3": true, ".dts": true,
	}
	officePDFExts = map[string]bool{
		".doc": true, ".ppt": true, ".wps": true, ".et": true, ".dps": true,
	}
)

type previewTarget struct {
	root   *os.Root
	rel    string
	libID  string
	libRel string
	full   string
	info   fs.FileInfo
}

func (s *Server) openPreviewTarget(r *http.Request) (previewTarget, error) {
	q := r.URL.Query()
	root, lib, rel, err := s.open(r, q.Get("lib"), q.Get("path"))
	if err != nil {
		return previewTarget{}, err
	}
	info, err := root.Stat(rel)
	if err != nil {
		root.Close()
		return previewTarget{}, err
	}
	if info.IsDir() {
		root.Close()
		return previewTarget{}, errBad("無法預覽資料夾")
	}
	return previewTarget{
		root:   root,
		rel:    rel,
		libID:  lib.ID,
		libRel: rel,
		full:   filepath.Join(lib.Path, filepath.FromSlash(rel)),
		info:   info,
	}, nil
}

func (s *Server) openSharePreviewTarget(r *http.Request) (previewTarget, shareRow, error) {
	root, sh, l, rel, libRel, err := s.shareTargetLib(r)
	if err != nil {
		return previewTarget{}, sh, err
	}
	info, err := root.Stat(rel)
	if err != nil {
		root.Close()
		return previewTarget{}, sh, err
	}
	if info.IsDir() {
		root.Close()
		return previewTarget{}, sh, errBad("無法預覽資料夾")
	}
	return previewTarget{
		root:   root,
		rel:    rel,
		libID:  l.ID,
		libRel: libRel,
		full:   filepath.Join(l.Path, filepath.FromSlash(libRel)),
		info:   info,
	}, sh, nil
}

func (s *Server) previewFile(w http.ResponseWriter, r *http.Request) error {
	t, err := s.openPreviewTarget(r)
	if err != nil {
		return err
	}
	defer t.root.Close()
	return s.servePreview(w, r, t)
}

func (s *Server) publicSharePreview(w http.ResponseWriter, r *http.Request) error {
	t, _, err := s.openSharePreviewTarget(r)
	if err != nil {
		return err
	}
	defer t.root.Close()
	return s.servePreview(w, r, t)
}

func previewCacheKey(t previewTarget, suffix string) string {
	h := sha256.Sum256([]byte(fmt.Sprintf("%s\x00%s\x00%d\x00%d\x00%s",
		t.libID, t.libRel, t.info.Size(), t.info.ModTime().UTC().UnixNano(), suffix)))
	return hex.EncodeToString(h[:])
}

func (s *Server) previewCachePath(key, ext string) string {
	return filepath.Join(s.cfg.DataDir, "previews", key[:2], key+ext)
}

type mediaProbeInfo struct {
	DurationSec float64             `json:"durationSec,omitempty"`
	Width       int                 `json:"width,omitempty"`
	Height      int                 `json:"height,omitempty"`
	VideoCodec  string              `json:"videoCodec,omitempty"`
	PixFmt      string              `json:"pixFmt,omitempty"`
	AudioCodec  string              `json:"audioCodec,omitempty"`
	AudioCh     int                 `json:"audioChannels,omitempty"`
	HasVideo    bool                `json:"hasVideo"`
	HasAudio    bool                `json:"hasAudio"`
	Subtitles   []mediaSubtitleInfo `json:"subtitles,omitempty"`
}

type mediaSubtitleInfo struct {
	Index int    `json:"index"`
	Codec string `json:"codec,omitempty"`
	Lang  string `json:"lang,omitempty"`
	Title string `json:"title,omitempty"`
}

func (s *Server) probeMediaDetail(ctx context.Context, full string) (mediaProbeInfo, error) {
	var out mediaProbeInfo
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	raw, err := exec.CommandContext(ctx, s.cfg.FFprobe,
		"-v", "error", "-print_format", "json", "-show_format", "-show_streams", full).Output()
	if err != nil {
		return out, err
	}
	var j struct {
		Streams []struct {
			Index     int               `json:"index"`
			CodecType string            `json:"codec_type"`
			CodecName string            `json:"codec_name"`
			PixFmt    string            `json:"pix_fmt"`
			Width     int               `json:"width"`
			Height    int               `json:"height"`
			Channels  int               `json:"channels"`
			Tags      map[string]string `json:"tags"`
		} `json:"streams"`
		Format struct {
			Duration string `json:"duration"`
		} `json:"format"`
	}
	if err := json.Unmarshal(raw, &j); err != nil {
		return out, err
	}
	if d, err := strconv.ParseFloat(j.Format.Duration, 64); err == nil && d > 0 {
		out.DurationSec = d
	}
	for _, st := range j.Streams {
		switch st.CodecType {
		case "video":
			if !out.HasVideo && st.CodecName != "mjpeg" && st.CodecName != "png" {
				out.HasVideo = true
				out.VideoCodec = st.CodecName
				out.PixFmt = st.PixFmt
				out.Width = st.Width
				out.Height = st.Height
			}
		case "audio":
			if !out.HasAudio {
				out.HasAudio = true
				out.AudioCodec = st.CodecName
				out.AudioCh = st.Channels
			}
		case "subtitle":
			// Only text-based subtitles convert cleanly to WebVTT via ffmpeg.
			switch strings.ToLower(st.CodecName) {
			case "subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text":
				out.Subtitles = append(out.Subtitles, mediaSubtitleInfo{
					Index: st.Index,
					Codec: st.CodecName,
					Lang:  st.Tags["language"],
					Title: st.Tags["title"],
				})
			}
		}
	}
	return out, nil
}

func (s *Server) servePreview(w http.ResponseWriter, r *http.Request, t previewTarget) error {
	q := r.URL.Query()
	ext := strings.ToLower(path.Ext(t.info.Name()))

	if q.Get("probe") == "audio" {
		return s.serveAudioMeta(w, r, t)
	}

	if q.Get("probe") == "1" {
		info, err := s.probeMediaDetail(r.Context(), t.full)
		if err != nil {
			return httpError{422, "無法讀取媒體資訊"}
		}
		writeJSON(w, 200, info)
		return nil
	}

	if sub := q.Get("sub"); sub != "" {
		idx, err := strconv.Atoi(sub)
		if err != nil || idx < 0 {
			return errBad("無效的字幕軌道")
		}
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, s.cfg.FFmpeg,
			"-v", "error", "-i", t.full, "-map", fmt.Sprintf("0:%d", idx), "-f", "webvtt", "pipe:1").Output()
		if err != nil {
			return httpError{422, "無法轉換字幕軌"}
		}
		w.Header().Set("Content-Type", "text/vtt; charset=utf-8")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Cache-Control", "private, max-age=3600")
		_, _ = w.Write(out)
		return nil
	}

	kind := q.Get("kind")
	if kind == "" {
		switch {
		case previewImageExts[ext]:
			kind = "image"
		case transcodeVideoExts[ext]:
			kind = "video"
		case transcodeAudioExts[ext]:
			kind = "audio"
		case officePDFExts[ext]:
			kind = "pdf"
		default:
			return errBad("這個檔案可以直接透過原始路徑預覽")
		}
	}

	switch kind {
	case "image":
		return s.serveImagePreview(w, r, t, ext)
	case "video":
		return s.serveVideoPreview(w, r, t, q.Get("t"))
	case "audio":
		return s.serveAudioPreview(w, r, t, q.Get("t"))
	case "peaks":
		return s.serveAudioPeaks(w, r, t)
	case "pdf":
		return s.serveOfficePDFPreview(w, r, t)
	default:
		return errBad("不支援的預覽類型")
	}
}

func (s *Server) serveImagePreview(w http.ResponseWriter, r *http.Request, t previewTarget, ext string) error {
	dst := s.previewCachePath(previewCacheKey(t, "img"), ".jpg")
	if _, err := os.Stat(dst); err != nil {
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		tmp := fmt.Sprintf("%s.tmp.%d.jpg", dst, time.Now().UnixNano())
		defer os.Remove(tmp)

		extracted := false
		if rawExts[ext] {
			if err := extractPreview(t.full, tmp); err == nil {
				extracted = true
			}
		}
		if !extracted {
			ctx, cancel := context.WithTimeout(r.Context(), 90*time.Second)
			defer cancel()
			args := []string{
				"-v", "error", "-y", "-i", t.full,
				"-frames:v", "1",
				scaleFlag(t.full), "scale='min(2400,iw)':'min(2400,ih)':force_original_aspect_ratio=decrease",
				"-q:v", "3", tmp,
			}
			if out, err := exec.CommandContext(ctx, s.cfg.FFmpeg, args...).CombinedOutput(); err != nil {
				return httpError{415, "無法產生此圖片的預覽：" + strings.TrimSpace(string(out))}
			}
		}
		if err := os.Rename(tmp, dst); err != nil {
			if _, serr := os.Stat(dst); serr != nil {
				return err
			}
		}
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", "inline; filename*=UTF-8''"+urlEscape(t.info.Name()+".jpg"))
	http.ServeFile(w, r, dst)
	return nil
}

func (s *Server) serveVideoPreview(w http.ResponseWriter, r *http.Request, t previewTarget, startStr string) error {
	var start float64
	if startStr != "" {
		v, err := strconv.ParseFloat(startStr, 64)
		if err != nil || v < 0 {
			return errBad("無效的播放時間位置")
		}
		start = v
	}

	probe, _ := s.probeMediaDetail(r.Context(), t.full)
	args := []string{"-v", "error"}
	if start > 0 {
		args = append(args, "-ss", strconv.FormatFloat(start, 'f', 3, 64))
	}
	args = append(args, "-i", t.full, "-map", "0:v:0", "-map", "0:a:0?")

	if probe.VideoCodec == "h264" && probe.PixFmt == "yuv420p" && probe.Width > 0 && probe.Width <= 1920 && probe.Height <= 1080 {
		args = append(args, "-c:v", "copy")
	} else {
		args = append(args,
			"-c:v", "libx264", "-preset", "veryfast", "-crf", "23", "-pix_fmt", "yuv420p",
			"-vf", "scale='min(1920,iw)':'min(1080,ih)':force_original_aspect_ratio=decrease,scale=trunc(iw/2)*2:trunc(ih/2)*2",
		)
	}
	if probe.AudioCodec == "aac" && probe.AudioCh > 0 && probe.AudioCh <= 2 {
		args = append(args, "-c:a", "copy")
	} else if probe.HasAudio {
		args = append(args, "-c:a", "aac", "-b:a", "192k", "-ac", "2")
	}
	args = append(args, "-movflags", "frag_keyframe+empty_moov+default_base_moof", "-f", "mp4", "pipe:1")

	cmd := exec.CommandContext(r.Context(), s.cfg.FFmpeg, args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	var stderr strings.Builder
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return httpError{500, "無法啟動影片轉碼：" + err.Error()}
	}

	buf := make([]byte, 32<<10)
	n, readErr := stdout.Read(buf)
	if n == 0 && readErr != nil {
		_ = cmd.Wait()
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = readErr.Error()
		}
		return httpError{415, "無法轉碼這部影片：" + msg}
	}

	w.Header().Set("Content-Type", "video/mp4")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if probe.DurationSec > 0 {
		w.Header().Set("X-Media-Duration", strconv.FormatFloat(probe.DurationSec, 'f', 3, 64))
	}
	_, _ = w.Write(buf[:n])
	_, _ = io.Copy(w, stdout)
	_ = cmd.Wait()
	return nil
}

func (s *Server) serveAudioPreview(w http.ResponseWriter, r *http.Request, t previewTarget, startStr string) error {
	var start float64
	if startStr != "" {
		v, err := strconv.ParseFloat(startStr, 64)
		if err != nil || v < 0 {
			return errBad("無效的播放時間位置")
		}
		start = v
	}

	args := []string{"-v", "error"}
	if start > 0 {
		args = append(args, "-ss", strconv.FormatFloat(start, 'f', 3, 64))
	}
	args = append(args, "-i", t.full, "-vn", "-c:a", "aac", "-b:a", "256k",
		"-movflags", "frag_keyframe+empty_moov+default_base_moof", "-f", "mp4", "pipe:1")

	cmd := exec.CommandContext(r.Context(), s.cfg.FFmpeg, args...)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	var stderr strings.Builder
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return httpError{500, "無法啟動音訊轉碼：" + err.Error()}
	}

	buf := make([]byte, 16<<10)
	n, readErr := stdout.Read(buf)
	if n == 0 && readErr != nil {
		_ = cmd.Wait()
		return httpError{415, "無法轉碼這個音訊檔案：" + strings.TrimSpace(stderr.String())}
	}

	w.Header().Set("Content-Type", "audio/mp4")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write(buf[:n])
	_, _ = io.Copy(w, stdout)
	_ = cmd.Wait()
	return nil
}

// audioMeta is what the audio preview shows beside the waveform; tags the file lacks stay empty.
type audioMeta struct {
	Title       string  `json:"title,omitempty"`
	Artist      string  `json:"artist,omitempty"`
	Album       string  `json:"album,omitempty"`
	Codec       string  `json:"codec,omitempty"`
	SampleRate  int     `json:"sampleRate,omitempty"`
	BitDepth    int     `json:"bitDepth,omitempty"`
	Bitrate     int     `json:"bitrate,omitempty"`
	DurationSec float64 `json:"durationSec,omitempty"`
	HasCover    bool    `json:"hasCover"`
}

func (s *Server) serveAudioMeta(w http.ResponseWriter, r *http.Request, t previewTarget) error {
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	raw, err := exec.CommandContext(ctx, s.cfg.FFprobe,
		"-v", "error", "-print_format", "json", "-show_format", "-show_streams", t.full).Output()
	if err != nil {
		return httpError{422, "無法讀取音訊資訊"}
	}
	// The file name tells AIFF from WAV; the title and album parseProbe guesses from the names are dropped below.
	name := t.info.Name()
	m := parseProbe(raw, name)
	if m.Title == strings.TrimSuffix(name, path.Ext(name)) {
		m.Title = ""
	}
	out := audioMeta{
		Title: m.Title, Artist: m.Artist, Album: m.Album, Codec: m.Codec,
		SampleRate: m.SampleRate, BitDepth: m.BitDepth, Bitrate: m.Bitrate,
		DurationSec: float64(m.DurationMs) / 1000, HasCover: m.HasPic,
	}
	if out.Artist == unknownArtist {
		out.Artist = ""
	}
	if out.Album == unknownAlbum {
		out.Album = ""
	}
	w.Header().Set("Cache-Control", "private, max-age=3600")
	writeJSON(w, 200, out)
	return nil
}

const audioPeakBars = 200

// serveAudioPeaks decodes the file once into a coarse waveform and caches it next to the other previews.
func (s *Server) serveAudioPeaks(w http.ResponseWriter, r *http.Request, t previewTarget) error {
	dst := s.previewCachePath(previewCacheKey(t, "peaks"), ".json")
	if _, err := os.Stat(dst); err != nil {
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Minute)
		defer cancel()
		cmd := exec.CommandContext(ctx, s.cfg.FFmpeg, "-v", "error", "-i", t.full,
			"-vn", "-ac", "1", "-ar", "4000", "-f", "s16le", "pipe:1")
		stdout, err := cmd.StdoutPipe()
		if err != nil {
			return err
		}
		var stderr strings.Builder
		cmd.Stderr = &stderr
		if err := cmd.Start(); err != nil {
			return httpError{500, "無法啟動音訊解碼：" + err.Error()}
		}
		peaks, perr := audioPeaks(stdout, audioPeakBars)
		if werr := cmd.Wait(); werr != nil || perr != nil {
			return httpError{415, "無法分析這個音訊檔案：" + strings.TrimSpace(stderr.String())}
		}
		body, _ := json.Marshal(peaks)
		tmp := fmt.Sprintf("%s.tmp.%d", dst, time.Now().UnixNano())
		if err := os.WriteFile(tmp, body, 0o644); err != nil {
			return err
		}
		if err := os.Rename(tmp, dst); err != nil {
			os.Remove(tmp)
			return err
		}
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	http.ServeFile(w, r, dst)
	return nil
}

// audioPeaks reads mono s16le PCM and returns n bars of peak amplitude scaled to 0–100 against the loudest bar.
func audioPeaks(rd io.Reader, n int) ([]int, error) {
	const chunk = 400 // 0.1 s at 4 kHz
	var chunks []int
	buf := make([]byte, chunk*2)
	for {
		k, err := io.ReadFull(rd, buf)
		if k >= 2 {
			peak := 0
			for i := 0; i+1 < k; i += 2 {
				v := int(int16(uint16(buf[i]) | uint16(buf[i+1])<<8))
				if v < 0 {
					v = -v
				}
				peak = max(peak, v)
			}
			chunks = append(chunks, peak)
		}
		if err == io.EOF || err == io.ErrUnexpectedEOF {
			break
		}
		if err != nil {
			return nil, err
		}
	}
	out := make([]int, n)
	if len(chunks) == 0 {
		return out, nil
	}
	loudest := 0
	for b := range out {
		lo, hi := b*len(chunks)/n, (b+1)*len(chunks)/n
		hi = max(hi, lo+1)
		for _, v := range chunks[min(lo, len(chunks)-1):min(hi, len(chunks))] {
			out[b] = max(out[b], v)
		}
		loudest = max(loudest, out[b])
	}
	if loudest > 0 {
		for b := range out {
			out[b] = out[b] * 100 / loudest
		}
	}
	return out, nil
}

func (s *Server) serveOfficePDFPreview(w http.ResponseWriter, r *http.Request, t previewTarget) error {
	soffice, err := exec.LookPath("soffice")
	if err != nil {
		return httpError{501, "伺服器未安裝 LibreOffice"}
	}
	dst := s.previewCachePath(previewCacheKey(t, "pdf"), ".pdf")
	if _, err := os.Stat(dst); err != nil {
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		tmpDir, err := os.MkdirTemp(filepath.Dir(dst), "soffice-*")
		if err != nil {
			return err
		}
		defer os.RemoveAll(tmpDir)
		ctx, cancel := context.WithTimeout(r.Context(), 60*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, soffice, "--headless", "--norestore", "--convert-to", "pdf", "--outdir", tmpDir, t.full)
		if out, err := cmd.CombinedOutput(); err != nil {
			return httpError{422, "文件轉換失敗：" + strings.TrimSpace(string(out))}
		}
		stem := strings.TrimSuffix(filepath.Base(t.full), filepath.Ext(t.full))
		pdfOut := filepath.Join(tmpDir, stem+".pdf")
		if err := os.Rename(pdfOut, dst); err != nil {
			return err
		}
	}
	w.Header().Set("Content-Type", "application/pdf")
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", "inline; filename*=UTF-8''"+urlEscape(t.info.Name()+".pdf"))
	http.ServeFile(w, r, dst)
	return nil
}

// ---- archive inspection and entry streaming ----

type archiveEntry struct {
	Idx            int       `json:"idx"`
	Path           string    `json:"path"`
	Name           string    `json:"name"`
	Dir            bool      `json:"dir"`
	Size           int64     `json:"size"`
	CompressedSize int64     `json:"compressedSize,omitempty"`
	Mtime          time.Time `json:"mtime,omitempty"`
}

func (s *Server) archiveFile(w http.ResponseWriter, r *http.Request) error {
	t, err := s.openPreviewTarget(r)
	if err != nil {
		return err
	}
	defer t.root.Close()
	return s.serveArchive(w, r, t, true)
}

func (s *Server) publicShareArchive(w http.ResponseWriter, r *http.Request) error {
	t, sh, err := s.openSharePreviewTarget(r)
	if err != nil {
		return err
	}
	defer t.root.Close()
	return s.serveArchive(w, r, t, sh.download)
}

func cleanArchiveEntryPath(raw string) (string, bool) {
	p := strings.ReplaceAll(raw, "\\", "/")
	p = strings.TrimLeft(p, "/")
	for strings.HasPrefix(p, "./") {
		p = strings.TrimPrefix(p, "./")
	}
	p = strings.TrimRight(p, "/")
	if p == "" || p == "." {
		return "", false
	}
	clean := path.Clean(p)
	if clean == "." || clean == ".." || strings.HasPrefix(clean, "../") || strings.HasPrefix(clean, "/") {
		return "", false
	}
	return clean, true
}

func decodeArchiveName(raw string, nonUTF8 bool) string {
	if utf8.ValidString(raw) && !nonUTF8 {
		return raw
	}
	if utf8.ValidString(raw) {
		return raw
	}
	if s, err := traditionalchinese.Big5.NewDecoder().String(raw); err == nil && utf8.ValidString(s) {
		return s
	}
	if s, err := simplifiedchinese.GBK.NewDecoder().String(raw); err == nil && utf8.ValidString(s) {
		return s
	}
	return strings.ToValidUTF8(raw, "\uFFFD")
}

func archiveKind(name string) string {
	low := strings.ToLower(name)
	switch {
	case strings.HasSuffix(low, ".tar.gz") || strings.HasSuffix(low, ".tgz"):
		return "tar.gz"
	case strings.HasSuffix(low, ".tar.bz2") || strings.HasSuffix(low, ".tbz2"):
		return "tar.bz2"
	case strings.HasSuffix(low, ".tar"):
		return "tar"
	case strings.HasSuffix(low, ".gz"):
		return "gz"
	case strings.HasSuffix(low, ".bz2"):
		return "bz2"
	case strings.HasSuffix(low, ".zip") || strings.HasSuffix(low, ".jar") || strings.HasSuffix(low, ".apk") || strings.HasSuffix(low, ".ipa") || strings.HasSuffix(low, ".cbz"):
		return "zip"
	default:
		return ""
	}
}

func (s *Server) serveArchive(w http.ResponseWriter, r *http.Request, t previewTarget, allowDownload bool) error {
	q := r.URL.Query()
	entryReq := q.Get("entry")
	idxReq := q.Get("idx")
	inline := q.Get("inline") == "1"

	if (entryReq != "" || idxReq != "") && !allowDownload && !inline {
		return httpError{403, "這個連結只能線上預覽"}
	}

	kind := archiveKind(t.info.Name())
	if kind == "" {
		return httpError{415, "目前僅支援預覽 ZIP、TAR、TAR.GZ、TAR.BZ2、GZ 與 BZ2 壓縮檔"}
	}

	f, err := t.root.Open(t.rel)
	if err != nil {
		return err
	}
	defer f.Close()

	// Extraction mode
	if entryReq != "" || idxReq != "" {
		wantIdx := -1
		if idxReq != "" {
			v, err := strconv.Atoi(idxReq)
			if err != nil || v < 0 {
				return errBad("無效的壓縮檔項目索引")
			}
			wantIdx = v
		}
		wantPath, _ := cleanArchiveEntryPath(entryReq)
		return streamArchiveEntry(w, f, t.info, kind, wantPath, wantIdx, inline)
	}

	// Listing mode
	entries, truncated, err := listArchiveEntries(f, t.info, kind)
	if err != nil {
		return httpError{422, "無法讀取壓縮檔內容：" + err.Error()}
	}
	writeJSON(w, 200, map[string]any{
		"format":    kind,
		"entries":   entries,
		"truncated": truncated,
	})
	return nil
}

func listArchiveEntries(f *os.File, info fs.FileInfo, kind string) ([]archiveEntry, bool, error) {
	entries := []archiveEntry{}
	truncated := false

	switch kind {
	case "zip":
		zr, err := zip.NewReader(f, info.Size())
		if err != nil {
			return nil, false, err
		}
		for i, zf := range zr.File {
			if len(entries) >= maxArchiveEntries {
				truncated = true
				break
			}
			decoded := decodeArchiveName(zf.Name, zf.NonUTF8)
			p, ok := cleanArchiveEntryPath(decoded)
			if !ok {
				continue
			}
			entries = append(entries, archiveEntry{
				Idx:            i,
				Path:           p,
				Name:           path.Base(p),
				Dir:            zf.FileInfo().IsDir() || strings.HasSuffix(zf.Name, "/"),
				Size:           int64(zf.UncompressedSize64),
				CompressedSize: int64(zf.CompressedSize64),
				Mtime:          zf.Modified,
			})
		}
		return entries, truncated, nil

	case "tar", "tar.gz", "tar.bz2":
		var rd io.Reader = f
		if kind == "tar.gz" {
			gz, err := gzip.NewReader(f)
			if err != nil {
				return nil, false, err
			}
			defer gz.Close()
			rd = gz
		} else if kind == "tar.bz2" {
			rd = bzip2.NewReader(f)
		}
		tr := tar.NewReader(rd)
		idx := 0
		for {
			hdr, err := tr.Next()
			if err == io.EOF {
				break
			}
			if err != nil {
				return nil, false, err
			}
			curIdx := idx
			idx++
			if len(entries) >= maxArchiveEntries {
				truncated = true
				break
			}
			p, ok := cleanArchiveEntryPath(decodeArchiveName(hdr.Name, false))
			if !ok {
				continue
			}
			entries = append(entries, archiveEntry{
				Idx:   curIdx,
				Path:  p,
				Name:  path.Base(p),
				Dir:   hdr.Typeflag == tar.TypeDir,
				Size:  hdr.Size,
				Mtime: hdr.ModTime,
			})
		}
		return entries, truncated, nil

	case "gz", "bz2":
		name := tTrimArchiveSuffix(info.Name(), "."+kind)
		entries = append(entries, archiveEntry{
			Idx:   0,
			Path:  name,
			Name:  name,
			Dir:   false,
			Size:  -1,
			Mtime: info.ModTime(),
		})
		return entries, false, nil
	}
	return entries, false, nil
}

func tTrimArchiveSuffix(name, suffix string) string {
	if len(name) > len(suffix) && strings.EqualFold(name[len(name)-len(suffix):], suffix) {
		return name[:len(name)-len(suffix)]
	}
	return name + ".out"
}

func writeArchiveStream(w http.ResponseWriter, name string, size int64, rd io.Reader, inline bool) error {
	if size > maxArchiveExtractBytes {
		return httpError{413, "壓縮檔內的單一檔案超過 100 MB 預覽上限，請下載整個壓縮檔"}
	}
	disp := "attachment"
	if inline {
		disp = "inline"
		if !strings.EqualFold(path.Ext(name), ".pdf") {
			w.Header().Set("Content-Security-Policy", "sandbox")
		}
	}
	ct := mime.TypeByExtension(path.Ext(name))
	if ct == "" {
		ct = "application/octet-stream"
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Disposition", disp+"; filename*=UTF-8''"+urlEscape(name))
	if size >= 0 {
		w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	}
	_, err := io.Copy(w, io.LimitReader(rd, maxArchiveExtractBytes+1))
	return err
}

func streamArchiveEntry(w http.ResponseWriter, f *os.File, info fs.FileInfo, kind, wantPath string, wantIdx int, inline bool) error {
	switch kind {
	case "zip":
		zr, err := zip.NewReader(f, info.Size())
		if err != nil {
			return httpError{422, "無法讀取 ZIP 檔案"}
		}
		for i, zf := range zr.File {
			decoded := decodeArchiveName(zf.Name, zf.NonUTF8)
			p, ok := cleanArchiveEntryPath(decoded)
			if !ok {
				continue
			}
			if (wantIdx >= 0 && i == wantIdx) || (wantIdx < 0 && p == wantPath) {
				if zf.FileInfo().IsDir() || strings.HasSuffix(zf.Name, "/") {
					return errBad("無法下載或預覽資料夾")
				}
				rc, err := zf.Open()
				if err != nil {
					return httpError{422, "無法解壓這個檔案（可能已加密或使用不支援的壓縮方式）"}
				}
				defer rc.Close()
				return writeArchiveStream(w, path.Base(p), int64(zf.UncompressedSize64), rc, inline)
			}
		}
		return errNotFound("找不到壓縮檔內的項目")

	case "tar", "tar.gz", "tar.bz2":
		var rd io.Reader = f
		if kind == "tar.gz" {
			gz, err := gzip.NewReader(f)
			if err != nil {
				return httpError{422, "無法讀取 GZIP 串流"}
			}
			defer gz.Close()
			rd = gz
		} else if kind == "tar.bz2" {
			rd = bzip2.NewReader(f)
		}
		tr := tar.NewReader(rd)
		idx := 0
		for {
			hdr, err := tr.Next()
			if err == io.EOF {
				break
			}
			if err != nil {
				return httpError{422, "無法讀取 TAR 封存檔"}
			}
			curIdx := idx
			idx++
			p, ok := cleanArchiveEntryPath(decodeArchiveName(hdr.Name, false))
			if !ok {
				continue
			}
			if (wantIdx >= 0 && curIdx == wantIdx) || (wantIdx < 0 && p == wantPath) {
				if hdr.Typeflag == tar.TypeDir {
					return errBad("無法下載或預覽資料夾")
				}
				return writeArchiveStream(w, path.Base(p), hdr.Size, tr, inline)
			}
		}
		return errNotFound("找不到壓縮檔內的項目")

	case "gz":
		gz, err := gzip.NewReader(f)
		if err != nil {
			return httpError{422, "無法讀取 GZIP 檔案"}
		}
		defer gz.Close()
		name := tTrimArchiveSuffix(info.Name(), ".gz")
		return writeArchiveStream(w, name, -1, gz, inline)

	case "bz2":
		name := tTrimArchiveSuffix(info.Name(), ".bz2")
		return writeArchiveStream(w, name, -1, bzip2.NewReader(f), inline)
	}
	return errNotFound("找不到壓縮檔內的項目")
}
