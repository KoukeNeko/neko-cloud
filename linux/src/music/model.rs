//! Music models (hand-written, as the Apple app's are, until the contract covers them) and the
//! library logic the Mac app runs on them: badges, 為你製作 mixes, stations and duplicate songs.

use gtk::glib;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

fn null_default<'de, D: serde::Deserializer<'de>, T: Default + Deserialize<'de>>(
    d: D,
) -> Result<T, D::Error> {
    Ok(Option::<T>::deserialize(d)?.unwrap_or_default())
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Track {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub album_id: String,
    pub artist_id: String,
    pub track: i64,
    pub disc: i64,
    pub year: i64,
    pub genre: String,
    pub duration_ms: i64,
    pub codec: String,
    pub sample_rate: i64,
    pub bit_depth: i64,
    pub bitrate: i64,
    pub has_cover: bool,
    pub added_at: String,
    pub fav: bool,
    /// The signed-in user's listens; older servers omit it.
    pub plays: Option<i64>,
    #[serde(deserialize_with = "null_default")]
    pub file: String,
    /// Only in a playlist: this entry's id there (the same song may be in it twice).
    pub item_id: Option<i64>,
}

impl Track {
    pub fn cover_id(&self) -> Option<&str> {
        self.has_cover.then_some(self.id.as_str())
    }
    pub fn plays(&self) -> i64 {
        self.plays.unwrap_or(0)
    }
    pub fn hires_badge(&self) -> Option<String> {
        (self.bit_depth >= 24 || self.sample_rate > 48000)
            .then(|| format!("{}/{}", self.bit_depth, khz(self.sample_rate)))
    }
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Album {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub artist_id: String,
    pub year: i64,
    #[serde(deserialize_with = "null_default")]
    pub released: String,
    pub tracks: i64,
    pub duration_ms: i64,
    pub cover_id: Option<String>,
    pub codec: String,
    pub bit_depth: i64,
    pub sample_rate: i64,
    pub added_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Artist {
    pub id: String,
    pub name: String,
    pub albums: i64,
    pub tracks: i64,
    pub cover_id: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    pub tracks: i64,
    pub duration_ms: i64,
    pub cover_id: Option<String>,
    pub updated_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Summary {
    pub albums: i64,
    pub tracks: i64,
    pub artists: i64,
    pub play_slots: Option<bool>,
    pub libraries: Option<Vec<MusicLibrary>>,
    /// The libraries chosen as music sources; [] is every library.
    pub music_libs: Option<Vec<String>>,
    pub upload_lib: Option<String>,
    pub upload_dir: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct MusicLibrary {
    pub id: String,
    pub name: String,
    pub tracks: i64,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct AlbumDetail {
    pub album: Album,
    pub tracks: Vec<Track>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct ArtistDetail {
    pub artist: Artist,
    pub albums: Vec<Album>,
}

#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default)]
pub struct PlaylistDetail {
    pub playlist: Playlist,
    pub tracks: Vec<Track>,
}

// ---- lyrics ----

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct LyricsReply {
    pub lyrics: String,
    pub synced: bool,
    #[serde(deserialize_with = "null_default")]
    pub source: String,
    pub lines: Option<Vec<ReplyLine>>,
    pub alternatives: Option<Vec<LyricsReply>>,
    pub quick: bool,
}

#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct ReplyLine {
    pub t: f64,
    pub text: String,
    pub words: Option<Vec<serde_json::Value>>,
    #[serde(deserialize_with = "null_default")]
    pub tr: String,
    /// The line's reading in katakana (asked for with kana=1).
    #[serde(deserialize_with = "null_default")]
    pub kana: String,
    #[serde(deserialize_with = "null_default")]
    pub ruby: Vec<Ruby>,
}

/// A piece of a line's text; `kana` is set on kanji pieces and is their katakana reading.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Ruby {
    pub text: String,
    pub kana: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Line {
    pub time: Option<f64>,
    pub text: String,
    pub translation: String,
    /// Katakana reading; empty when the line has none. Older cached lyrics lack it.
    #[serde(default)]
    pub kana: String,
    /// The text cut so each kanji run carries its reading; empty from older servers.
    #[serde(default)]
    pub ruby: Vec<Ruby>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Lyrics {
    pub lines: Vec<Line>,
    pub synced: bool,
    pub words: bool,
    pub source: String,
}

impl Lyrics {
    /// Where the lyrics came from, for the source menu.
    pub fn source_name(&self) -> Option<&'static str> {
        Some(match self.source.as_str() {
            "local" => "本機歌詞",
            "betterlyrics" => "Better Lyrics",
            "lyricsplus" => "LyricsPlus",
            "binilyrics" => "BiniLyrics",
            "kugou" => "酷狗音樂",
            "qq" => "QQ 音樂",
            "netease" => "網易雲音樂",
            "lrclib" => "LRCLIB",
            _ => return None,
        })
    }

    /// The line being sung at `t` seconds.
    pub fn current(&self, t: f64) -> Option<usize> {
        if !self.synced {
            return None;
        }
        self.lines.iter().rposition(|l| l.time.unwrap_or(0.0) <= t)
    }

    pub fn has_translation(&self) -> bool {
        self.lines.iter().any(|l| !l.translation.is_empty())
    }
}

impl LyricsReply {
    /// This reply and its alternatives, as versions to choose between.
    pub fn versions(self) -> Vec<Lyrics> {
        let alts = self.alternatives.clone().unwrap_or_default();
        std::iter::once(self)
            .chain(alts)
            .map(LyricsReply::version)
            .collect()
    }

    fn version(self) -> Lyrics {
        let lines = match self.lines {
            Some(lines) if !lines.is_empty() => {
                let words = lines
                    .iter()
                    .any(|l| l.words.as_ref().is_some_and(|w| !w.is_empty()));
                let synced = self.synced;
                let lines = lines
                    .into_iter()
                    .map(|l| Line {
                        time: synced.then_some(l.t),
                        text: l.text,
                        translation: l.tr,
                        kana: l.kana,
                        ruby: l.ruby,
                    })
                    .collect();
                return Lyrics {
                    lines,
                    synced,
                    words,
                    source: self.source,
                };
            }
            _ if self.synced => parse_lrc(&self.lyrics),
            _ if self.lyrics.is_empty() => vec![],
            _ => self
                .lyrics
                .split('\n')
                .map(|t| Line {
                    time: None,
                    text: t.to_string(),
                    translation: String::new(),
                    kana: String::new(),
                    ruby: vec![],
                })
                .collect(),
        };
        Lyrics {
            lines,
            synced: self.synced,
            words: false,
            source: self.source,
        }
    }
}

/// "[00:01.50][01:02]a" as two timed lines, sorted by time.
pub fn parse_lrc(s: &str) -> Vec<Line> {
    let mut out: Vec<(f64, String)> = vec![];
    for raw in s.lines() {
        let mut rest = raw;
        let mut times = vec![];
        while let Some(close) = rest
            .strip_prefix('[')
            .and_then(|r| r.find(']').map(|i| (r, i)))
        {
            let (r, i) = close;
            if let Some((m, sec)) = r[..i].split_once(':')
                && let (Ok(m), Ok(sec)) = (m.parse::<f64>(), sec.parse::<f64>())
            {
                times.push(m * 60.0 + sec);
            }
            rest = &r[i + 1..];
        }
        for t in times {
            out.push((t, rest.trim().to_string()));
        }
    }
    out.sort_by(|a, b| a.0.total_cmp(&b.0));
    out.into_iter()
        .map(|(t, text)| Line {
            time: Some(t),
            text,
            translation: String::new(),
            kana: String::new(),
            ruby: vec![],
        })
        .collect()
}

/// 日文讀音: how a line's reading shows above it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reading {
    Off,
    Hiragana,
    Katakana,
}

impl Reading {
    pub const ALL: [Reading; 3] = [Reading::Off, Reading::Hiragana, Reading::Katakana];

    /// The saved name, the Mac's JapaneseLyricReading raw value.
    pub fn key(self) -> &'static str {
        match self {
            Reading::Off => "off",
            Reading::Hiragana => "hiragana",
            Reading::Katakana => "katakana",
        }
    }

    pub fn from_key(key: &str) -> Reading {
        Reading::ALL
            .into_iter()
            .find(|r| r.key() == key)
            .unwrap_or(Reading::Off)
    }

    pub fn title(self) -> &'static str {
        match self {
            Reading::Off => "關閉",
            Reading::Hiragana => "平假名",
            Reading::Katakana => "片假名",
        }
    }

    /// The server sends katakana; each hiragana sits 0x60 below its katakana.
    pub fn text(self, kana: &str) -> String {
        if self != Reading::Hiragana {
            return kana.to_string();
        }
        kana.chars()
            .map(|c| match c as u32 {
                0x30A1..=0x30F6 | 0x30FD..=0x30FE => char::from_u32(c as u32 - 0x60).unwrap_or(c),
                _ => c,
            })
            .collect()
    }
}

// ---- audio formats ----

/// "96", "44.1"
pub fn khz(rate: i64) -> String {
    if rate % 1000 == 0 {
        (rate / 1000).to_string()
    } else {
        format!("{:.1}", rate as f64 / 1000.0)
    }
}

/// "FLAC 24/96", or just the codec for lossy files.
pub fn format_badge(codec: &str, bit_depth: i64, sample_rate: i64) -> String {
    if bit_depth <= 0 || sample_rate <= 0 {
        return codec.to_string();
    }
    format!("{codec} {bit_depth}/{}", khz(sample_rate))
}

pub fn is_lossless(codec: &str) -> bool {
    let c = codec.to_uppercase();
    ["FLAC", "ALAC", "WAV", "PCM", "AIF", "DSD", "DSF"]
        .iter()
        .any(|k| c.contains(k))
}

/// Hi-Res Lossless: 24-bit+ above 48 kHz, 88.2 kHz and up, or DSD.
pub fn is_hires(codec: &str, bit_depth: i64, sample_rate: i64) -> bool {
    if !is_lossless(codec) {
        return false;
    }
    let c = codec.to_uppercase();
    c.contains("DSD")
        || c.contains("DSF")
        || (bit_depth >= 24 && sample_rate > 48000)
        || sample_rate >= 88200
}

/// "FLAC · 24-bit / 96 kHz · 2,845 kbps"
pub fn detailed_spec(t: &Track) -> String {
    let mut parts = vec![];
    if !t.codec.is_empty() {
        parts.push(t.codec.clone());
    }
    if t.bit_depth > 0 && t.sample_rate > 0 {
        parts.push(format!("{}-bit / {} kHz", t.bit_depth, khz(t.sample_rate)));
    } else if t.sample_rate > 0 {
        parts.push(format!("{} kHz", khz(t.sample_rate)));
    }
    if t.bitrate > 0 {
        parts.push(format!("{} kbps", group(t.bitrate)));
    }
    parts.join(" · ")
}

fn group(n: i64) -> String {
    let s = n.to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// "2 小時 48 分鐘" or "24 分鐘"
pub fn total_length(ms: i64) -> String {
    let m = ms / 60000;
    if m >= 60 {
        format!("{} 小時 {} 分鐘", m / 60, m % 60)
    } else {
        format!("{} 分鐘", m.max(1))
    }
}

/// 全部, 高解析度, 無損 and the codecs, as the format menu offers them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    All,
    HiRes,
    Lossless,
    Flac,
    Alac,
    Pcm,
    Dsd,
}

impl Format {
    pub const ALL: [Format; 7] = [
        Format::All,
        Format::HiRes,
        Format::Lossless,
        Format::Flac,
        Format::Alac,
        Format::Pcm,
        Format::Dsd,
    ];

    pub fn title(self) -> &'static str {
        match self {
            Format::All => "全部",
            Format::HiRes => "高解析度",
            Format::Lossless => "無損",
            Format::Flac => "FLAC",
            Format::Alac => "ALAC",
            Format::Pcm => "WAV / AIFF",
            Format::Dsd => "DSD",
        }
    }

    pub fn matches(self, codec: &str, bit_depth: i64, sample_rate: i64) -> bool {
        let c = codec.to_uppercase();
        match self {
            Format::All => true,
            Format::HiRes => is_hires(codec, bit_depth, sample_rate),
            Format::Lossless => is_lossless(codec),
            Format::Flac => c.contains("FLAC"),
            Format::Alac => c.contains("ALAC"),
            Format::Pcm => c.contains("WAV") || c.contains("AIF") || c.contains("PCM"),
            Format::Dsd => c.contains("DSD") || c.contains("DSF"),
        }
    }
}

// ---- library logic ----

/// One of each song: the same file kept in two libraries is listed once, as the copy that is a
/// favorite or played most. Playlists keep what was added to them, so they skip this.
pub fn distinct_songs(tracks: Vec<Track>) -> Vec<Track> {
    let key = |t: &Track| {
        format!(
            "{}|{}|{}|{}|{}",
            t.album_id,
            t.disc,
            t.track,
            t.title,
            t.duration_ms / 1000
        )
    };
    let rank = |t: &Track| (t.fav, t.plays());
    let mut best: HashMap<String, usize> = HashMap::new();
    for (i, t) in tracks.iter().enumerate() {
        let k = key(t);
        match best.get(&k) {
            Some(&b) if rank(&tracks[b]) >= rank(t) => {}
            _ => {
                best.insert(k, i);
            }
        }
    }
    let mut seen = HashSet::new();
    tracks
        .iter()
        .filter_map(|t| {
            let k = key(t);
            seen.insert(k.clone()).then(|| tracks[best[&k]].clone())
        })
        .collect()
}

/// The genre most of the songs carry, lowercased; None when none has one.
pub fn main_genre<'a>(tracks: impl IntoIterator<Item = &'a Track>) -> Option<String> {
    let mut counts: HashMap<String, usize> = HashMap::new();
    for t in tracks {
        let g = t.genre.trim().to_lowercase();
        if !g.is_empty() {
            *counts.entry(g).or_default() += 1;
        }
    }
    counts
        .into_iter()
        .max_by(|a, b| a.1.cmp(&b.1).then_with(|| b.0.cmp(&a.0)))
        .map(|(g, _)| g)
}

/// The artist's songs with those of the artists who share their main genre.
pub fn artist_station(id: &str, library: &[Track]) -> Vec<Track> {
    let mut by_artist: HashMap<&str, Vec<&Track>> = HashMap::new();
    for t in library {
        by_artist.entry(t.artist_id.as_str()).or_default().push(t);
    }
    let mine = main_genre(by_artist.get(id).cloned().unwrap_or_default());
    let mut out: Vec<Track> = by_artist
        .get(id)
        .map(|v| v.iter().map(|t| (*t).clone()).collect())
        .unwrap_or_default();
    if let Some(g) = mine {
        for (a, songs) in &by_artist {
            if *a != id && main_genre(songs.iter().copied()).as_deref() == Some(g.as_str()) {
                out.extend(songs.iter().map(|t| (*t).clone()));
            }
        }
    }
    out
}

/// The first track of each album, in order, standing in for that album.
pub fn unique_albums(tracks: &[Track]) -> Vec<Track> {
    let mut seen = HashSet::new();
    tracks
        .iter()
        .filter(|t| seen.insert(t.album_id.clone()))
        .cloned()
        .collect()
}

/// Shuffles the same way all day, so 為你製作 stays put until tomorrow (SplitMix64 on the day).
pub struct DailyShuffle(u64);

impl DailyShuffle {
    pub fn today() -> Self {
        let days = glib::DateTime::now_local()
            .map(|d| d.to_unix() + d.utc_offset().as_seconds())
            .unwrap_or(0)
            / 86400;
        DailyShuffle(days as u64)
    }

    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    pub fn shuffle<T>(&mut self, v: &mut [T]) {
        for i in (1..v.len()).rev() {
            let j = (self.next() % (i as u64 + 1)) as usize;
            v.swap(i, j);
        }
    }
}

/// A list made from the library for 為你製作 or 電台.
#[derive(Clone, Debug)]
pub struct Mix {
    pub kind: String,
    pub name: String,
    pub subtitle: String,
    pub tint: &'static str,
    pub tracks: Vec<Track>,
}

/// 每日精選 for the three most played genres, then 重新發現: songs never played.
pub fn daily_mixes(library: &[Track], rng: &mut DailyShuffle) -> Vec<Mix> {
    let mut by_genre: HashMap<String, Vec<&Track>> = HashMap::new();
    for t in library.iter().filter(|t| !t.genre.trim().is_empty()) {
        by_genre
            .entry(t.genre.trim().to_lowercase())
            .or_default()
            .push(t);
    }
    let mut genres: Vec<(String, Vec<&Track>)> = by_genre.into_iter().collect();
    genres.sort_by(|a, b| {
        let (pa, pb) = (
            a.1.iter().map(|t| t.plays()).sum::<i64>(),
            b.1.iter().map(|t| t.plays()).sum::<i64>(),
        );
        pb.cmp(&pa)
            .then(b.1.len().cmp(&a.1.len()))
            .then(a.0.cmp(&b.0))
    });
    let tints = ["pink", "orange", "teal"];
    let mut mixes = vec![];
    for (i, (_, songs)) in genres.iter().take(3).enumerate() {
        // Half what is played most in the genre, half what has not been played yet.
        let mut loved: Vec<&Track> = songs.iter().copied().filter(|t| t.plays() > 0).collect();
        loved.sort_by_key(|t| std::cmp::Reverse(t.plays()));
        loved.truncate(15);
        let mut fresh: Vec<&Track> = songs.iter().copied().filter(|t| t.plays() == 0).collect();
        rng.shuffle(&mut fresh);
        fresh.truncate(30 - loved.len());
        let mut tracks: Vec<Track> = loved.into_iter().chain(fresh).cloned().collect();
        rng.shuffle(&mut tracks);
        if tracks.len() < 5 {
            continue;
        }
        mixes.push(Mix {
            kind: "每日精選".into(),
            name: (i + 1).to_string(),
            subtitle: top_artists(&tracks),
            tint: tints[i],
            tracks,
        });
    }
    let mut unplayed: Vec<Track> = library.iter().filter(|t| t.plays() == 0).cloned().collect();
    rng.shuffle(&mut unplayed);
    unplayed.truncate(30);
    if unplayed.len() >= 5 {
        let subtitle = format!("{} 首未曾播放", unplayed.len());
        mixes.push(Mix {
            kind: "未曾播放".into(),
            name: "重新發現".into(),
            subtitle,
            tint: "green",
            tracks: unplayed,
        });
    }
    mixes
}

/// 「A、B、C 和更多」: the three artists the list has most of.
fn top_artists(tracks: &[Track]) -> String {
    let mut counts: HashMap<&str, usize> = HashMap::new();
    for t in tracks.iter().filter(|t| !t.artist.is_empty()) {
        *counts.entry(&t.artist).or_default() += 1;
    }
    let mut list: Vec<(&str, usize)> = counts.iter().map(|(a, n)| (*a, *n)).collect();
    list.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let top: Vec<&str> = list.iter().take(3).map(|(a, _)| *a).collect();
    top.join("、")
        + if counts.len() > top.len() {
            " 和更多"
        } else {
            ""
        }
}

/// Plays per artist, for 最常播放 sorting and stations.
pub fn artist_plays(tracks: &[Track]) -> HashMap<String, i64> {
    let mut plays = HashMap::new();
    for t in tracks {
        *plays.entry(t.artist_id.clone()).or_default() += t.plays();
    }
    plays
}

/// Songs by the list's artists or in its genres that it does not have yet; most played first.
pub fn recommendations(list: &[Track], library: &[Track]) -> Vec<Track> {
    if list.is_empty() {
        return vec![];
    }
    let have: HashSet<&str> = list.iter().map(|t| t.id.as_str()).collect();
    let artists: HashSet<&str> = list.iter().map(|t| t.artist_id.as_str()).collect();
    let genres: HashSet<String> = list
        .iter()
        .map(|t| t.genre.to_lowercase())
        .filter(|g| !g.is_empty())
        .collect();
    let mut out: Vec<Track> = library
        .iter()
        .filter(|t| {
            !have.contains(t.id.as_str())
                && (artists.contains(t.artist_id.as_str())
                    || genres.contains(&t.genre.to_lowercase()))
        })
        .cloned()
        .collect();
    out.sort_by_key(|t| std::cmp::Reverse(t.plays()));
    out.truncate(5);
    out
}

/// "2021-01-06" as 2021年1月6日.
pub fn release_date(iso: &str) -> Option<String> {
    let mut p = iso.splitn(3, '-').map(|x| x.parse::<u32>().ok());
    let (y, m, d) = (p.next()??, p.next()??, p.next()??);
    Some(format!("{y}年{m}月{d}日"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn t(id: &str, artist: &str, genre: &str, plays: i64) -> Track {
        Track {
            id: id.into(),
            title: id.into(),
            artist: artist.into(),
            artist_id: artist.into(),
            album_id: id.into(),
            genre: genre.into(),
            plays: Some(plays),
            ..Default::default()
        }
    }

    #[test]
    fn readings_turn_katakana_into_hiragana() {
        assert_eq!(
            Reading::Hiragana.text("ヨルシカ・ガッコウ ー"),
            "よるしか・がっこう ー"
        );
        assert_eq!(Reading::Katakana.text("ヨル"), "ヨル");
        assert_eq!(
            Reading::from_key(Reading::Katakana.key()),
            Reading::Katakana
        );
        assert_eq!(Reading::from_key(""), Reading::Off);
    }

    #[test]
    fn badges_and_specs() {
        assert_eq!(format_badge("FLAC", 24, 96000), "FLAC 24/96");
        assert_eq!(format_badge("FLAC", 16, 44100), "FLAC 16/44.1");
        assert_eq!(format_badge("AAC", 0, 44100), "AAC");
        assert!(is_hires("FLAC", 24, 96000));
        assert!(!is_hires("FLAC", 16, 44100));
        assert!(!is_hires("AAC", 24, 96000));
        let tr = Track {
            codec: "FLAC".into(),
            bit_depth: 24,
            sample_rate: 96000,
            bitrate: 2845,
            ..Default::default()
        };
        assert_eq!(detailed_spec(&tr), "FLAC · 24-bit / 96 kHz · 2,845 kbps");
        assert_eq!(total_length(168 * 60000), "2 小時 48 分鐘");
        assert_eq!(total_length(10_000), "1 分鐘");
    }

    #[test]
    fn lrc_lines_sorted() {
        let l = parse_lrc("[ar:x]\n[00:01.50][01:02]a\nb");
        assert_eq!(
            l.iter().map(|l| l.time).collect::<Vec<_>>(),
            vec![Some(1.5), Some(62.0)]
        );
        let ly = Lyrics {
            lines: l,
            synced: true,
            ..Default::default()
        };
        assert_eq!(ly.current(0.5), None);
        assert_eq!(ly.current(2.0), Some(0));
        assert_eq!(ly.current(70.0), Some(1));
    }

    #[test]
    fn duplicates_keep_the_favorite() {
        let mut a = t("a", "x", "", 1);
        let mut b = t("b", "x", "", 5);
        a.album_id = "al".into();
        b.album_id = "al".into();
        b.title = "a".into();
        b.fav = true;
        let out = distinct_songs(vec![a, b]);
        assert_eq!(out.len(), 1);
        assert_eq!(out[0].id, "b");
    }

    #[test]
    fn mixes_are_stable_within_a_day() {
        let lib: Vec<Track> = (0..40)
            .map(|i| {
                t(
                    &i.to_string(),
                    &format!("a{}", i % 4),
                    if i % 2 == 0 { "Jazz" } else { "Pop" },
                    i % 3,
                )
            })
            .collect();
        let a = daily_mixes(&lib, &mut DailyShuffle(7));
        let b = daily_mixes(&lib, &mut DailyShuffle(7));
        assert_eq!(
            a.iter()
                .map(|m| m.tracks.iter().map(|t| t.id.clone()).collect::<Vec<_>>())
                .collect::<Vec<_>>(),
            b.iter()
                .map(|m| m.tracks.iter().map(|t| t.id.clone()).collect::<Vec<_>>())
                .collect::<Vec<_>>()
        );
        assert_eq!(a[0].kind, "每日精選");
        assert!(a.iter().any(|m| m.name == "重新發現"));
    }

    #[test]
    fn stations_follow_the_main_genre() {
        let lib = vec![
            t("1", "a", "Jazz", 0),
            t("2", "b", "jazz", 0),
            t("3", "c", "Rock", 0),
        ];
        let ids: Vec<String> = artist_station("a", &lib)
            .into_iter()
            .map(|t| t.id)
            .collect();
        assert_eq!(ids, vec!["1", "2"]);
    }

    #[test]
    fn lyric_replies_become_versions() {
        let r: LyricsReply = serde_json::from_str(r#"{"lyrics":"[00:01]a","synced":true,"source":"local","lines":[{"t":1,"text":"a","tr":"A"}],"alternatives":[{"lyrics":"[00:02]b","synced":true,"source":"lrclib"}]}"#).unwrap();
        let v = r.versions();
        assert_eq!(v.len(), 2);
        assert_eq!(v[0].lines[0].translation, "A");
        assert_eq!(v[1].lines[0].time, Some(2.0));
        assert_eq!(v[1].source_name(), Some("LRCLIB"));
    }
}
