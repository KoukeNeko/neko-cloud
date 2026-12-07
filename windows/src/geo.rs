//! Web Mercator math and screen-space clustering for the Places map.
//! Positions are normalized world coordinates: x, y in 0..1, y pointing down.

use std::collections::HashMap;

pub const TILE: f64 = 256.0;
pub const MIN_ZOOM: u32 = 2;
pub const MAX_ZOOM: u32 = 17;

pub fn project(lat: f64, lon: f64) -> (f64, f64) {
    let lat = lat.clamp(-85.0511, 85.0511).to_radians();
    ((lon + 180.0) / 360.0, (1.0 - (lat.tan() + 1.0 / lat.cos()).ln() / std::f64::consts::PI) / 2.0)
}

/// World size in pixels at zoom `z`.
pub fn world(z: u32) -> f64 {
    TILE * (1u64 << z) as f64
}

pub struct Cluster {
    pub x: f64, // drawn at the members' average position
    pub y: f64,
    pub members: Vec<usize>, // indices into the input, in input order
}

/// Greedy clustering: each point joins the first cluster whose anchor is within
/// `radius` pixels at zoom `z`, otherwise it starts one. Feed points newest-first
/// so each cluster is anchored on, and covered by, its newest photo.
pub fn cluster(points: &[(f64, f64)], z: u32, radius: f64) -> Vec<Cluster> {
    let w = world(z);
    let mut out: Vec<Cluster> = vec![];
    let mut grid: HashMap<(i64, i64), Vec<usize>> = HashMap::new();
    for (i, &(x, y)) in points.iter().enumerate() {
        let (px, py) = (x * w, y * w);
        let (gx, gy) = ((px / radius).floor() as i64, (py / radius).floor() as i64);
        let hit = (-1..=1)
            .flat_map(|dx| (-1..=1).map(move |dy| (gx + dx, gy + dy)))
            .filter_map(|k| grid.get(&k))
            .flatten()
            .copied()
            .find(|&c| (out[c].x * w - px).abs() < radius && (out[c].y * w - py).abs() < radius);
        match hit {
            Some(c) => out[c].members.push(i),
            None => {
                grid.entry((gx, gy)).or_default().push(out.len());
                out.push(Cluster { x, y, members: vec![i] });
            }
        }
    }
    // Anchors decided membership; draw each pin at its members' average instead.
    for c in &mut out {
        let n = c.members.len() as f64;
        c.x = c.members.iter().map(|&i| points[i].0).sum::<f64>() / n;
        c.y = c.members.iter().map(|&i| points[i].1).sum::<f64>() / n;
    }
    out
}

/// The highest zoom that shows every point in a `w` x `h` view, and its center.
// shortcut: ignores the antimeridian, so a library spanning Japan and Hawaii fits the long way round; fine until someone has that library.
pub fn fit(points: &[(f64, f64)], w: f64, h: f64) -> (u32, (f64, f64)) {
    if points.is_empty() {
        return (MIN_ZOOM, (0.5, 0.42));
    }
    let (mut x0, mut y0, mut x1, mut y1) = (1.0f64, 1.0f64, 0.0f64, 0.0f64);
    for &(x, y) in points {
        (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x), y1.max(y));
    }
    let mut z = 14; // a single place opens at neighbourhood level, not street level
    while z > MIN_ZOOM && ((x1 - x0) * world(z) > w - 160.0 || (y1 - y0) * world(z) > h - 160.0) {
        z -= 1;
    }
    (z, ((x0 + x1) / 2.0, (y0 + y1) / 2.0))
}

/// Tiles covering a `w` x `h` view centred on `c`: (x wrapped, x unwrapped, y, left, top).
pub fn tiles(z: u32, c: (f64, f64), w: f64, h: f64) -> Vec<(u32, i64, u32, f64, f64)> {
    let ww = world(z);
    let n = 1i64 << z;
    let (ox, oy) = (c.0 * ww - w / 2.0, c.1 * ww - h / 2.0);
    let mut out = vec![];
    for ty in ((oy / TILE).floor() as i64).max(0)..=(((oy + h) / TILE).floor() as i64).min(n - 1) {
        for tx in (ox / TILE).floor() as i64..=((ox + w) / TILE).floor() as i64 {
            out.push((tx.rem_euclid(n) as u32, tx, ty as u32, tx as f64 * TILE - ox, ty as f64 * TILE - oy));
        }
    }
    out
}

/// Names a group of photos after the folder most of them sit in ("2026/京都旅行/a.jpg" -> "京都旅行").
pub fn place_label<'a>(paths: impl Iterator<Item = &'a str>) -> String {
    let mut count: HashMap<&str, usize> = HashMap::new();
    let mut order: Vec<&str> = vec![];
    for p in paths {
        let dir = p.rsplit('/').nth(1).unwrap_or("");
        if !dir.is_empty() {
            let n = count.entry(dir).or_insert(0);
            if *n == 0 {
                order.push(dir);
            }
            *n += 1;
        }
    }
    // Ties go to the folder seen first, i.e. the newest photo's.
    order
        .into_iter()
        .fold(None, |best: Option<&str>, d| match best {
            Some(b) if count[b] >= count[d] => Some(b),
            _ => Some(d),
        })
        .map(String::from)
        .unwrap_or_else(|| t!("geo.place.unknown").into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn projection_and_tiles() {
        let (x, y) = project(0.0, 0.0);
        assert!((x - 0.5).abs() < 1e-9 && (y - 0.5).abs() < 1e-9);
        let (x, y) = project(85.0511, -180.0);
        assert!(x.abs() < 1e-9 && y.abs() < 1e-4);
        let (x, y) = project(34.9858, 135.7588); // Kyoto: z14 tile x = 14370
        assert_eq!((x * 16384.0) as u32, 14370);
        assert!(y > 0.39 && y < 0.40);
        // A 512x256 view centred on a tile corner needs 2x1 tiles plus the partial edges.
        let t = tiles(2, (0.5, 0.5), 512.0, 256.0);
        assert_eq!(t.len(), 6);
        assert!(t.iter().all(|&(x, _, y, _, _)| x < 4 && y < 4));
        assert_eq!(tiles(1, (0.0, 0.5), 256.0, 256.0).iter().filter(|t| t.1 < 0).count(), 2); // wraps west of x=0
    }

    #[test]
    fn clusters_and_fit() {
        let kyoto = project(35.0116, 135.7681);
        let osaka = project(34.6937, 135.5023);
        let taipei = project(25.033, 121.5654);
        let pts = [kyoto, osaka, taipei, kyoto];
        let c = cluster(&pts, 4, 56.0);
        assert_eq!(c.len(), 2);
        assert_eq!(c[0].members, vec![0, 1, 3]);
        assert_eq!(cluster(&pts, 12, 56.0).len(), 3);
        let (z, _) = fit(&pts, 900.0, 700.0);
        assert!((3..=6).contains(&z), "zoom {z}");
        assert_eq!(fit(&[kyoto], 900.0, 700.0).0, 14);
    }

    #[test]
    fn labels() {
        assert_eq!(place_label(["2026/京都旅行/a.jpg", "2026/京都旅行/b.jpg", "大阪/c.jpg"].into_iter()), "京都旅行");
        assert_eq!(place_label(["x/a.jpg", "y/b.jpg"].into_iter()), "x");
        assert_eq!(place_label(["a.jpg"].into_iter()), "這個地點");
    }
}
