package main

import (
	"archive/zip"
	"bufio"
	"context"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/jackc/pgx/v5"
	"golang.org/x/text/encoding/traditionalchinese"
)

// Offline reverse geocoding: the GeoNames "cities15000" table (towns with 15k+ people), downloaded once
// into NEKO_DATA. Lookups never leave the NAS. NEKO_GEONAMES=off turns place names off.

type city struct {
	lat, lon float64
	name     string
}

type geocoder struct {
	cells map[[2]int][]city // 1° grid
}

var (
	geoMu     sync.Mutex
	geoReady  *geocoder
	geoFailed time.Time
)

func (s *Server) geonamesFile() string {
	return filepath.Join(s.cfg.DataDir, "geonames", "cities15000.txt")
}

// loadGeocoder reads (and if needed downloads) the city table. Safe to call repeatedly.
func (s *Server) loadGeocoder(ctx context.Context) *geocoder {
	geoMu.Lock()
	defer geoMu.Unlock()
	if geoReady != nil || s.cfg.GeoNamesURL == "off" || time.Since(geoFailed) < time.Hour {
		return geoReady
	}
	file := s.geonamesFile()
	if _, err := os.Stat(file); err != nil {
		if err := downloadGeoNames(ctx, s.cfg.GeoNamesURL, file); err != nil {
			geoFailed = time.Now() // retried by the next backfill after an hour
			log.Printf("place names unavailable: %v", err)
			return nil
		}
	}
	f, err := os.Open(file)
	if err != nil {
		return nil
	}
	defer f.Close()
	g, err := parseGeoNames(f)
	if err != nil {
		log.Printf("place names: %v", err)
		return nil
	}
	geoReady = g
	return g
}

func downloadGeoNames(ctx context.Context, url, dst string) error {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", url, nil)
	req.Header.Set("User-Agent", "nekod/"+version)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("download %s: %s", url, resp.Status)
	}
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	tmp := dst + ".zip"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, io.LimitReader(resp.Body, 64<<20))
	out.Close()
	defer os.Remove(tmp)
	if err != nil {
		return err
	}
	zr, err := zip.OpenReader(tmp)
	if err != nil {
		return err
	}
	defer zr.Close()
	for _, zf := range zr.File {
		if !strings.HasSuffix(zf.Name, ".txt") {
			continue
		}
		rc, err := zf.Open()
		if err != nil {
			return err
		}
		o, err := os.Create(dst + ".tmp")
		if err != nil {
			rc.Close()
			return err
		}
		_, err = io.Copy(o, io.LimitReader(rc, 256<<20))
		rc.Close()
		o.Close()
		if err != nil {
			return err
		}
		return os.Rename(dst+".tmp", dst)
	}
	return fmt.Errorf("no table in %s", url)
}

func parseGeoNames(r io.Reader) (*geocoder, error) {
	g := &geocoder{cells: map[[2]int][]city{}}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 1<<20), 4<<20)
	n := 0
	for sc.Scan() {
		f := strings.Split(sc.Text(), "\t")
		if len(f) < 9 {
			continue
		}
		lat, e1 := strconv.ParseFloat(f[4], 64)
		lon, e2 := strconv.ParseFloat(f[5], 64)
		if e1 != nil || e2 != nil {
			continue
		}
		c := city{lat, lon, cityName(f[1], f[3])}
		k := [2]int{int(math.Floor(lat)), int(math.Floor(lon))}
		g.cells[k] = append(g.cells[k], c)
		n++
	}
	if n == 0 {
		return nil, fmt.Errorf("empty GeoNames table")
	}
	return g, sc.Err()
}

// Traditional forms preferred when both spellings encode in Big5 (臺北 over 台北).
const tradChars = "臺灣蓮門東車馬長樂張區縣羅漢陽慶廣蘭鄉義島雲豐興寧義會鳳廈閩黃龍鹽銀圖嶺彰淡蘆園里頭橋樹壢邊雞籠瀋陽灘澤濱鎮溝"

// cityName prefers a Traditional Chinese name from the alternate names, then the GeoNames name.
// A name with a character Big5 cannot encode is Simplified (or Japanese shinjitai), so it is skipped
// rather than shown next to Traditional names; among the rest, tradChars breaks ties like 臺北 vs 台北.
func cityName(name, alternates string) string {
	big5 := traditionalchinese.Big5.NewEncoder()
	best, bestScore := "", math.MinInt
	for _, a := range strings.Split(alternates, ",") {
		han := 0
		for _, r := range a {
			if unicode.Is(unicode.Han, r) {
				han++
			}
		}
		if han == 0 || han != len([]rune(a)) {
			continue
		}
		if _, err := big5.String(a); err != nil {
			continue
		}
		score := 0
		for _, r := range a {
			if strings.ContainsRune(tradChars, r) {
				score += 2
			}
		}
		score = score*10 - len([]rune(a)) // then the shorter name
		if score > bestScore {
			best, bestScore = a, score
		}
	}
	if best != "" {
		return best
	}
	return name
}

// nearest returns the closest town within 40 km, or "".
func (g *geocoder) nearest(lat, lon float64) string {
	bi, bj := int(math.Floor(lat)), int(math.Floor(lon))
	best, bestD := "", 40.0
	for di := -1; di <= 1; di++ {
		for dj := -1; dj <= 1; dj++ {
			for _, c := range g.cells[[2]int{bi + di, bj + dj}] {
				if d := haversineKm(lat, lon, c.lat, c.lon); d < bestD {
					best, bestD = c.name, d
				}
			}
		}
	}
	return best
}

func haversineKm(lat1, lon1, lat2, lon2 float64) float64 {
	const r = 6371
	p1, p2 := lat1*math.Pi/180, lat2*math.Pi/180
	dp, dl := p2-p1, (lon2-lon1)*math.Pi/180
	a := math.Sin(dp/2)*math.Sin(dp/2) + math.Cos(p1)*math.Cos(p2)*math.Sin(dl/2)*math.Sin(dl/2)
	return 2 * r * math.Asin(math.Sqrt(a))
}

// placeName looks up a town name; nil when place names are unavailable (the row is retried by backfill).
func (s *Server) placeName(lat, lon float64) *string {
	g := s.loadGeocoder(context.Background())
	if g == nil {
		return nil
	}
	n := g.nearest(lat, lon)
	return &n
}

// backfill fills in place names, Live Photo pairs and ML results for rows indexed before those existed.
func (s *Server) backfill(ctx context.Context) {
	if s.loadGeocoder(ctx) != nil {
		// Recompute every name, not only missing ones, so a naming fix (e.g. Simplified → Traditional) reaches old rows.
		// shortcut: reads all geotagged rows each start; track a naming version once libraries reach ~1M photos.
		rows, err := s.db.Query(ctx, `SELECT id::text, lat, lon, place FROM assets WHERE lat IS NOT NULL`)
		if err == nil {
			type r struct {
				id       string
				place    *string // nil: never looked up; "": no town nearby
				lat, lon float64
			}
			list, _ := pgx.CollectRows(rows, func(row pgx.CollectableRow) (r, error) {
				var x r
				return x, row.Scan(&x.id, &x.lat, &x.lon, &x.place)
			})
			n := 0
			for _, x := range list {
				if p := *s.placeName(x.lat, x.lon); x.place == nil || *x.place != p {
					s.db.Exec(ctx, `UPDATE assets SET place=$2 WHERE id=$1`, x.id, p)
					n++
				}
			}
			if n > 0 {
				log.Printf("place names: updated %d photos", n)
			}
		}
	}
	if rows, err := s.db.Query(ctx, `SELECT id::text FROM assets WHERE kind='image' AND thumb_ready AND live_id IS NULL AND NOT missing
		AND EXISTS (SELECT 1 FROM assets v WHERE v.library_id = assets.library_id AND v.kind='video' AND NOT v.hidden AND v.duration_ms <= 4000
			AND lower(regexp_replace(v.rel_path, '\.[^./]+$', '')) = lower(regexp_replace(assets.rel_path, '\.[^./]+$', '')))`); err == nil {
		ids, _ := pgx.CollectRows(rows, pgx.RowTo[string])
		for _, id := range ids {
			s.pairLivePhoto(ctx, id)
		}
	}
	if s.cfg.MLURL != "" {
		rows, err := s.db.Query(ctx, `SELECT id::text FROM assets WHERE kind='image' AND thumb_ready AND NOT ml_done AND NOT missing AND deleted_at IS NULL`)
		if err == nil {
			ids, _ := pgx.CollectRows(rows, pgx.RowTo[string])
			for _, id := range ids {
				s.enqueue(ctx, "ml_asset", map[string]string{"asset": id})
			}
		}
	}
}
