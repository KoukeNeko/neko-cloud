package cloud.neko.app

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color

enum class NowPlayingTab(val label: String) {
    COVER("封面"),
    LYRICS("歌詞"),
    QUEUE("佇列"),
    SIGNAL("訊號"),
    EQ("EQ"),
}

enum class ReplayGainMode(val label: String) {
    OFF("關閉"),
    ALBUM("專輯"),
    TRACK("單曲"),
}

enum class RepeatMode(val label: String) {
    OFF("不重複"),
    ALL("全部重複"),
    ONE("單曲重複"),
}

data class LrcLine(
    val timeSec: Int,
    val text: String,
    val translation: String? = null,
)

data class BookletPage(
    val kicker: String,
    val title: String,
    val body: String,
    val credits: List<Pair<String, String>>,
    val footerLeft: String,
)

data class MusicTrack(
    val id: String,
    val albumId: String,
    val trackNo: Int,
    val title: String,
    val artist: String,
    val album: String,
    val durationSec: Int,
    val formatLabel: String,
    val sampleRateLabel: String,
    val bitrateLabel: String,
    val drLabel: String,
    val isCueSplit: Boolean = false,
    val lrc: List<LrcLine> = emptyList(),
    val peaks: List<Float> = defaultWaveformPeaks,
)

data class MusicAlbum(
    val id: String,
    val title: String,
    val artist: String,
    val year: Int,
    val genre: String,
    val formatBadge: String,
    val fullFormat: String,
    val drBadge: String,
    val hasCue: Boolean,
    val hasBooklet: Boolean,
    val isHiRes: Boolean,
    val primaryColor: Color,
    val secondaryColor: Color,
    val deepColor: Color,
    val bookletPages: List<BookletPage> = emptyList(),
)

data class NasMusicEntry(
    val id: String,
    val name: String,
    val subtitle: String,
    val kind: NasEntryKind,
    val albumId: String? = null,
    val trackId: String? = null,
)

enum class NasEntryKind { FOLDER, DSD_FOLDER, FLAC, CUE, BOOKLET }

data class EqPreset(
    val name: String,
    val gains: List<Float>, // 32Hz, 125Hz, 1kHz, 4kHz, 16kHz in dB (-8..+8)
    val preampDb: Float,
)

data class SignalStage(
    val category: String,
    val title: String,
    val detail: String,
    val tone: SignalTone,
)

enum class SignalTone { PRIMARY, MINT, MUTED }

private val defaultWaveformPeaks = listOf(
    0.26f, 0.48f, 0.72f, 0.90f, 0.62f, 0.40f, 0.56f, 0.82f, 0.96f, 0.74f,
    0.48f, 0.34f, 0.64f, 0.88f, 0.78f, 0.52f, 0.38f, 0.66f, 0.94f, 0.80f,
    0.58f, 0.44f, 0.70f, 0.86f, 0.62f, 0.40f, 0.52f, 0.76f, 0.68f, 0.46f,
    0.32f, 0.58f, 0.84f, 0.72f, 0.44f, 0.30f,
)

val EqPresets = listOf(
    EqPreset("AutoEQ · HD 650", listOf(2.5f, 0.5f, -0.8f, 2.2f, 1.4f), -1.5f),
    EqPreset("Flat 直通", listOf(0f, 0f, 0f, 0f, 0f), 0f),
    EqPreset("人聲溫潤", listOf(1.0f, 1.8f, 2.4f, 0.6f, -0.5f), -1.2f),
    EqPreset("爵士現場", listOf(2.0f, 0.8f, -0.4f, 1.8f, 2.6f), -1.8f),
)

val EqBandLabels = listOf("32Hz", "125Hz", "1kHz", "4kHz", "16kHz")

/**
 * Central state for the Neko Cloud audiophile music player.
 * Uses curated Hi-Res / DSD / CUE mock fixtures until the NAS music indexing API lands.
 */
object MusicStore {
    val albums: List<MusicAlbum> = listOf(
        MusicAlbum(
            id = "kind-of-blue",
            title = "Kind of Blue",
            artist = "Miles Davis",
            year = 1959,
            genre = "Jazz",
            formatBadge = "24/192",
            fullFormat = "FLAC 24/192",
            drBadge = "DR14",
            hasCue = true,
            hasBooklet = true,
            isHiRes = true,
            primaryColor = Color(0xFF2C688A),
            secondaryColor = Color(0xFF15344B),
            deepColor = Color(0xFF0B1B29),
            bookletPages = listOf(
                BookletPage(
                    kicker = "Columbia 30th Street Studio · New York",
                    title = "KIND OF BLUE — LINER NOTES",
                    body = "Recorded March 2 & April 22, 1959 on three-track analog tape. Transferred directly from the original prime master at 24-bit / 192 kHz PCM with zero dynamic range compression.",
                    credits = listOf(
                        "TRUMPET" to "Miles Davis",
                        "TENOR SAX" to "John Coltrane",
                        "ALTO SAX" to "Cannonball Adderley",
                        "PIANO" to "Bill Evans / W. Kelly",
                        "BASS" to "Paul Chambers",
                        "MASTERING" to "Mark Wilder (2013)",
                    ),
                    footerLeft = "ARCHIVE EDITION · DR14",
                ),
                BookletPage(
                    kicker = "Tape Transfer & Mastering Chain",
                    title = "ANALOG TO 24/192 PCM",
                    body = "Original 1/2-inch 3-track master reels played back on a custom-calibrated Ampex 300 transport through discrete Class-A preamplifiers into an UltraAnalog A/D converter.",
                    credits = listOf(
                        "SOURCE TAPE" to "3-Track 15 ips",
                        "A/D CLOCK" to "192.0 kHz Master",
                        "BIT DEPTH" to "24-bit Linear PCM",
                        "DYNAMIC RANGE" to "DR14 (Uncompressed)",
                        "CUE SHEET" to "UTF-8 Verified",
                        "CHECKSUM" to "AccurateRip OK",
                    ),
                    footerLeft = "TECHNICAL NOTES · 24/192",
                ),
                BookletPage(
                    kicker = "Session Discography · 1959",
                    title = "TRACK RECORDING DATES",
                    body = "Side One (So What, Freddie Freeloader, Blue in Green) was captured in a single afternoon on March 2, 1959. Side Two (All Blues, Flamenco Sketches) followed on April 22, 1959.",
                    credits = listOf(
                        "01 SO WHAT" to "Mar 2 · 09:22",
                        "02 FREDDIE" to "Mar 2 · 09:46",
                        "03 BLUE IN GREEN" to "Mar 2 · 05:37",
                        "04 ALL BLUES" to "Apr 22 · 11:33",
                        "05 FLAMENCO" to "Apr 22 · 09:26",
                        "STUDIO" to "30th St. Church",
                    ),
                    footerLeft = "SESSION LOG · COMPLETE",
                ),
            ),
        ),
        MusicAlbum(
            id = "async",
            title = "async",
            artist = "坂本龍一",
            year = 2017,
            genre = "Ambient / Classical",
            formatBadge = "DSD64",
            fullFormat = "DSD64 2.8MHz",
            drBadge = "DR13",
            hasCue = false,
            hasBooklet = true,
            isHiRes = true,
            primaryColor = Color(0xFF6A4E2B),
            secondaryColor = Color(0xFF281F15),
            deepColor = Color(0xFF14110D),
            bookletPages = listOf(
                BookletPage(
                    kicker = "KAB America · New York",
                    title = "ASYNC — SOUND SCULPTURE",
                    body = "Captured in native 1-bit DSD64 (2.8224 MHz) preserving the micro-transients of prepared piano, rain glass, and modular synthesizers.",
                    credits = listOf(
                        "COMPOSER" to "Ryuichi Sakamoto",
                        "FORMAT" to "DSF · DSD64 1-bit",
                        "SAMPLE RATE" to "2.8224 MHz",
                        "MIXING" to "ZAK (Tokyo)",
                    ),
                    footerLeft = "NATIVE DSD64 · DR13",
                ),
            ),
        ),
        MusicAlbum(
            id = "one-last-kiss",
            title = "One Last Kiss",
            artist = "宇多田光",
            year = 2021,
            genre = "J-Pop / Electronic",
            formatBadge = "24/96",
            fullFormat = "FLAC 24/96",
            drBadge = "DR10",
            hasCue = false,
            hasBooklet = false,
            isHiRes = true,
            primaryColor = Color(0xFF5A3175),
            secondaryColor = Color(0xFF251535),
            deepColor = Color(0xFF120B1A),
        ),
        MusicAlbum(
            id = "waltz-for-debby",
            title = "Waltz for Debby",
            artist = "Bill Evans Trio",
            year = 1961,
            genre = "Live Jazz",
            formatBadge = "CUE 24/192",
            fullFormat = "CUE · FLAC 24/192",
            drBadge = "DR15",
            hasCue = true,
            hasBooklet = false,
            isHiRes = true,
            primaryColor = Color(0xFF245945),
            secondaryColor = Color(0xFF122E24),
            deepColor = Color(0xFF0A1914),
        ),
    )

    val tracks: List<MusicTrack> = listOf(
        MusicTrack(
            id = "t-so-what",
            albumId = "kind-of-blue",
            trackNo = 1,
            title = "So What",
            artist = "Miles Davis",
            album = "Kind of Blue",
            durationSec = 562,
            formatLabel = "FLAC 24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "5,412 kbps",
            drLabel = "DR14",
            lrc = listOf(
                LrcLine(0, "[00:00] 鋼琴與低音提琴引子", "Bill Evans & Paul Chambers 自由節奏序奏"),
                LrcLine(34, "[00:34] 主題進入 · D Dorian 調式", "低音提琴奏出標誌性問句，管樂回應 So What"),
                LrcLine(102, "[01:42] Miles Davis 小號獨奏", "極簡留白與冷靜線條，30 街錄音室自然殘響"),
                LrcLine(196, "[03:16] John Coltrane 次中音薩克斯風獨奏", "密集音群推進張力，完整保留 DR14 動態"),
                LrcLine(312, "[05:12] Cannonball Adderley 中音薩克斯風獨奏", "溫暖藍調語彙與明亮銅管泛音"),
                LrcLine(428, "[07:08] Bill Evans 鋼琴和弦獨奏", "Quartal Voicing 現代爵士和聲"),
                LrcLine(510, "[08:30] 主題再現與淡出", "全體合奏回到最初的調式對話"),
            ),
        ),
        MusicTrack(
            id = "t-freddie",
            albumId = "kind-of-blue",
            trackNo = 2,
            title = "Freddie Freeloader",
            artist = "Miles Davis",
            album = "Kind of Blue",
            durationSec = 586,
            formatLabel = "FLAC 24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "5,280 kbps",
            drLabel = "DR13",
        ),
        MusicTrack(
            id = "t-blue-in-green",
            albumId = "kind-of-blue",
            trackNo = 3,
            title = "Blue in Green",
            artist = "Miles Davis",
            album = "Kind of Blue",
            durationSec = 337,
            formatLabel = "FLAC 24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "4,910 kbps",
            drLabel = "DR15",
        ),
        MusicTrack(
            id = "t-all-blues",
            albumId = "kind-of-blue",
            trackNo = 4,
            title = "All Blues",
            artist = "Miles Davis",
            album = "Kind of Blue",
            durationSec = 693,
            formatLabel = "24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "5,340 kbps",
            drLabel = "DR14",
            isCueSplit = true,
        ),
        MusicTrack(
            id = "t-flamenco",
            albumId = "kind-of-blue",
            trackNo = 5,
            title = "Flamenco Sketches",
            artist = "Miles Davis",
            album = "Kind of Blue",
            durationSec = 566,
            formatLabel = "24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "5,110 kbps",
            drLabel = "DR14",
            isCueSplit = true,
        ),
        MusicTrack(
            id = "t-andata",
            albumId = "async",
            trackNo = 1,
            title = "andata",
            artist = "坂本龍一",
            album = "async",
            durationSec = 274,
            formatLabel = "DSD64",
            sampleRateLabel = "2.8 MHz",
            bitrateLabel = "5,644 kbps",
            drLabel = "DR13",
            lrc = listOf(
                LrcLine(0, "管風琴持續低音與鋼琴獨白", "原生 1-bit DSD64 空間錄音"),
                LrcLine(68, "緩慢推進的和聲轉折", "微動態細節與琴鍵機械觸感"),
                LrcLine(152, "電子合成器環境聲景融入", "靜謐綿延的餘韻"),
            ),
        ),
        MusicTrack(
            id = "t-solari",
            albumId = "async",
            trackNo = 2,
            title = "solari",
            artist = "坂本龍一",
            album = "async",
            durationSec = 262,
            formatLabel = "DSD64",
            sampleRateLabel = "2.8 MHz",
            bitrateLabel = "5,644 kbps",
            drLabel = "DR14",
        ),
        MusicTrack(
            id = "t-one-last-kiss",
            albumId = "one-last-kiss",
            trackNo = 1,
            title = "One Last Kiss",
            artist = "宇多田光",
            album = "One Last Kiss",
            durationSec = 252,
            formatLabel = "FLAC 24/96",
            sampleRateLabel = "96 kHz",
            bitrateLabel = "3,120 kbps",
            drLabel = "DR10",
            lrc = listOf(
                LrcLine(12, "初めてのルーブルは", "第一次造訪羅浮宮的時候"),
                LrcLine(24, "なんてことはなかったわ", "其實並沒有覺得多特別"),
                LrcLine(42, "私だけのモナリザ もうとっくに出会ってたから", "因為屬於我的蒙娜麗莎 早就已經遇見了"),
                LrcLine(88, "初めてあなたを見た あの日動き出した歯車", "第一次看見你的那天 命運的齒輪開始轉動"),
                LrcLine(102, "Oh, oh, oh, oh, oh — 忘れられない人", "令人無法忘懷的那個人"),
                LrcLine(126, "もう分かっているよ この世の終わりでも", "我早已明白 即使世界迎來終結"),
                LrcLine(148, "年をとっても忘れられない人", "即使年華老去也無法忘懷的人"),
                LrcLine(174, "吹き抜ける風のように", "宛如拂過的微風一般"),
            ),
        ),
        MusicTrack(
            id = "t-waltz-debby",
            albumId = "waltz-for-debby",
            trackNo = 1,
            title = "Waltz for Debby (Live at Village Vanguard)",
            artist = "Bill Evans Trio",
            album = "Waltz for Debby",
            durationSec = 419,
            formatLabel = "CUE 24/192",
            sampleRateLabel = "192 kHz",
            bitrateLabel = "5,190 kbps",
            drLabel = "DR15",
            isCueSplit = true,
        ),
    )

    val nasEntries: List<NasMusicEntry> = listOf(
        NasMusicEntry("n1", "Miles Davis - Kind of Blue [24-192]", "5 FLAC · 1 CUE · 1 PDF · 已快取", NasEntryKind.FOLDER, albumId = "kind-of-blue"),
        NasMusicEntry("n2", "Ryuichi Sakamoto - async [DSD64]", "14 DSF · 2.8 MHz · 3.12 GB", NasEntryKind.DSD_FOLDER, albumId = "async"),
        NasMusicEntry("n3", "01. So What.flac", "FLAC 24/192 · 362 MB · DR14", NasEntryKind.FLAC, albumId = "kind-of-blue", trackId = "t-so-what"),
        NasMusicEntry("n4", "Kind_of_Blue_Master.cue", "CUE 分軌表 · 5 首索引 · UTF-8", NasEntryKind.CUE, albumId = "kind-of-blue"),
        NasMusicEntry("n5", "Digital_Booklet_1959.pdf", "數位冊頁 · 3 頁精選 · 18.4 MB", NasEntryKind.BOOKLET, albumId = "kind-of-blue"),
        NasMusicEntry("n6", "One Last Kiss [24-96].flac", "FLAC 24/96 · 88.4 MB · 含雙語 .lrc", NasEntryKind.FLAC, albumId = "one-last-kiss", trackId = "t-one-last-kiss"),
    )

    // Playback state
    var currentTrack by mutableStateOf(tracks.first())
    var isPlaying by mutableStateOf(true)
    var positionSec by mutableIntStateOf(196)
    var shuffle by mutableStateOf(false)
    var repeatMode by mutableStateOf(RepeatMode.ALL)
    val favorites = mutableStateListOf("t-so-what", "t-one-last-kiss", "t-andata")
    val cachedAlbums = mutableStateListOf("kind-of-blue")
    val queue = mutableStateListOf(
        tracks[0],
        tracks[1],
        tracks[5],
        tracks[7],
        tracks[8],
        tracks[2],
    )

    // Overlay & sheet state
    var nowPlayingOpen by mutableStateOf(false)
    var nowPlayingTab by mutableStateOf(NowPlayingTab.COVER)
    var bookletAlbumId by mutableStateOf<String?>(null)

    // Audiophile DSP & output state
    var usbExclusiveEnabled by mutableStateOf(true)
    var outputDevice by mutableStateOf("FiiO KA17 · USB DAC")
    var peqEnabled by mutableStateOf(false)
    var activePresetName by mutableStateOf(EqPresets.first().name)
    val bandGains = mutableStateListOf(2.5f, 0.5f, -0.8f, 2.2f, 1.4f)
    var preampDb by mutableFloatStateOf(-1.5f)
    var replayGainMode by mutableStateOf(ReplayGainMode.OFF)
    var crossfeedEnabled by mutableStateOf(false)
    var gaplessEnabled by mutableStateOf(true)

    fun albumFor(track: MusicTrack): MusicAlbum = albums.firstOrNull { it.id == track.albumId } ?: albums.first()
    fun albumById(id: String): MusicAlbum = albums.firstOrNull { it.id == id } ?: albums.first()
    fun tracksForAlbum(id: String): List<MusicTrack> = tracks.filter { it.albumId == id }
    fun isFavorite(trackId: String): Boolean = trackId in favorites
    fun isAlbumCached(albumId: String): Boolean = albumId in cachedAlbums

    val isBitPerfect: Boolean
        get() = usbExclusiveEnabled && !peqEnabled && replayGainMode == ReplayGainMode.OFF && !crossfeedEnabled

    fun signalStages(): List<SignalStage> {
        val t = currentTrack
        val dspActive = peqEnabled || replayGainMode != ReplayGainMode.OFF || crossfeedEnabled
        val dspSummary = buildList {
            if (peqEnabled) add("PEQ")
            if (replayGainMode != ReplayGainMode.OFF) add("RG ${replayGainMode.label}")
            if (crossfeedEnabled) add("Crossfeed")
        }.joinToString(" · ")
        return listOf(
            SignalStage(
                category = "來源",
                title = t.formatLabel,
                detail = "${t.bitrateLabel} · ${t.drLabel}",
                tone = SignalTone.PRIMARY,
            ),
            SignalStage(
                category = "解碼",
                title = if (t.formatLabel.startsWith("DSD")) "DSD 原生" else "PCM 32-bit",
                detail = t.sampleRateLabel,
                tone = SignalTone.PRIMARY,
            ),
            SignalStage(
                category = "DSP",
                title = if (dspActive) dspSummary else "Bypass",
                detail = "",
                tone = if (dspActive) SignalTone.PRIMARY else SignalTone.MUTED,
            ),
            SignalStage(
                category = "輸出",
                title = if (usbExclusiveEnabled) outputDevice else "系統音訊",
                detail = if (usbExclusiveEnabled) "${t.sampleRateLabel} · USB 獨佔" else "48 kHz SRC",
                tone = if (isBitPerfect) SignalTone.MINT else SignalTone.PRIMARY,
            ),
        )
    }

    fun playTrack(track: MusicTrack, openPlayer: Boolean = false) {
        currentTrack = track
        positionSec = if (track.lrc.isNotEmpty()) track.lrc.getOrNull(1)?.timeSec ?: 0 else 0
        isPlaying = true
        if (queue.none { it.id == track.id }) queue.add(0, track)
        if (openPlayer) nowPlayingOpen = true
    }

    fun playAlbum(albumId: String, shuffled: Boolean = false) {
        val list = tracksForAlbum(albumId).let { if (shuffled) it.shuffled() else it }
        if (list.isEmpty()) return
        queue.clear()
        queue.addAll(list)
        shuffle = shuffled
        playTrack(list.first(), openPlayer = true)
    }

    fun togglePlay() {
        isPlaying = !isPlaying
    }

    fun seekTo(sec: Int) {
        positionSec = sec.coerceIn(0, currentTrack.durationSec)
    }

    fun next() {
        if (queue.isEmpty()) return
        val idx = queue.indexOfFirst { it.id == currentTrack.id }
        val nextIdx = if (idx < 0) 0 else (idx + 1) % queue.size
        playTrack(queue[nextIdx])
    }

    fun prev() {
        if (positionSec > 5) {
            positionSec = 0
            return
        }
        if (queue.isEmpty()) return
        val idx = queue.indexOfFirst { it.id == currentTrack.id }
        val prevIdx = if (idx <= 0) queue.lastIndex else idx - 1
        playTrack(queue[prevIdx])
    }

    fun toggleFavorite(trackId: String) {
        if (trackId in favorites) {
            favorites.remove(trackId)
            Toast.show("已從我的最愛移除")
        } else {
            favorites.add(trackId)
            Toast.show("已加入我的最愛")
        }
    }

    fun toggleAlbumCache(albumId: String) {
        val a = albumById(albumId)
        if (albumId in cachedAlbums) {
            cachedAlbums.remove(albumId)
            Toast.show("已清除「${a.title}」離線快取")
        } else {
            cachedAlbums.add(albumId)
            Toast.show("已離線快取「${a.title}」(${a.fullFormat})")
        }
    }

    fun moveQueueItem(index: Int, delta: Int) {
        val target = index + delta
        if (index !in queue.indices || target !in queue.indices) return
        val item = queue.removeAt(index)
        queue.add(target, item)
    }

    fun removeFromQueue(trackId: String) {
        if (queue.size <= 1) return
        queue.removeAll { it.id == trackId }
    }

    fun applyPreset(preset: EqPreset) {
        activePresetName = preset.name
        preset.gains.forEachIndexed { i, v -> if (i < bandGains.size) bandGains[i] = v }
        preampDb = preset.preampDb
        peqEnabled = preset.gains.any { it != 0f }
    }

    fun setBandGain(index: Int, db: Float) {
        if (index !in bandGains.indices) return
        bandGains[index] = db.coerceIn(-8f, 8f)
        activePresetName = "自訂曲線"
        peqEnabled = true
    }

    fun cycleReplayGain() {
        replayGainMode = when (replayGainMode) {
            ReplayGainMode.OFF -> ReplayGainMode.ALBUM
            ReplayGainMode.ALBUM -> ReplayGainMode.TRACK
            ReplayGainMode.TRACK -> ReplayGainMode.OFF
        }
    }

    fun openPlayerAt(tab: NowPlayingTab) {
        nowPlayingTab = tab
        nowPlayingOpen = true
    }
}

fun formatDuration(sec: Int): String {
    val s = sec.coerceAtLeast(0)
    return "%02d:%02d".format(s / 60, s % 60)
}
