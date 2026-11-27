package cloud.neko.app

import androidx.activity.compose.BackHandler
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

/**
 * Floating Liquid-Glass Mini Player sitting right above the bottom navigation bar.
 */
@Composable
fun FloatingMiniPlayer(modifier: Modifier = Modifier) {
    val cs = MaterialTheme.colorScheme
    val track = MusicStore.currentTrack
    val album = MusicStore.albumFor(track)

    // Advance playback clock smoothly while playing
    LaunchedEffect(MusicStore.isPlaying, track.id) {
        while (MusicStore.isPlaying) {
            delay(1000L)
            if (MusicStore.positionSec < track.durationSec) {
                MusicStore.positionSec += 1
            } else {
                MusicStore.next()
            }
        }
    }

    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp)
            .glass(strong = true, shape = CircleShape)
            .clickable { MusicStore.nowPlayingOpen = true }
            .padding(start = 8.dp, end = 8.dp, top = 7.dp, bottom = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        AlbumArtwork(album, Modifier.size(40.dp), cornerRadius = 20.dp, showLabels = false)
        Column(Modifier.weight(1f)) {
            Text(
                "${track.title} · ${track.artist}",
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Box(
                    Modifier
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(if (MusicStore.isBitPerfect) MusicMint else cs.primary),
                )
                Text(
                    "${track.formatLabel} · ${track.drLabel}",
                    fontFamily = FontFamily.Monospace,
                    fontSize = 10.5.sp,
                    color = cs.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Box(
            Modifier
                .size(38.dp)
                .clip(CircleShape)
                .background(cs.primary)
                .clickable { MusicStore.togglePlay() },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                if (MusicStore.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                if (MusicStore.isPlaying) "暫停" else "播放",
                Modifier.size(20.dp),
                tint = cs.onPrimary,
            )
        }
    }
}

/**
 * Full-Screen Audiophile Now Playing Overlay with 5 tabs: Cover / Lyrics / Queue / Signal Path / 5-Band PEQ.
 */
@Composable
fun NowPlayingOverlay() {
    val cs = MaterialTheme.colorScheme
    val track = MusicStore.currentTrack
    val album = MusicStore.albumFor(track)

    BackHandler(enabled = MusicStore.nowPlayingOpen) {
        MusicStore.nowPlayingOpen = false
    }

    Box(
        Modifier
            .fillMaxSize()
            .background(cs.background)
            .background(
                Brush.radialGradient(
                    colors = listOf(album.primaryColor.copy(alpha = 0.36f), Color.Transparent),
                    center = Offset(500f, 380f),
                    radius = 900f,
                ),
            )
            .windowInsetsPadding(WindowInsets.statusBars)
            .windowInsetsPadding(WindowInsets.navigationBars),
    ) {
        Column(Modifier.fillMaxSize().padding(horizontal = 18.dp, vertical = 8.dp)) {
            // Top bar
            Row(
                Modifier.fillMaxWidth().height(48.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                IconButton(onClick = { MusicStore.nowPlayingOpen = false }) {
                    Icon(Icons.Filled.KeyboardArrowDown, "收合", Modifier.size(26.dp))
                }
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.weight(1f)) {
                    Text(
                        if (MusicStore.isBitPerfect) "無損直出" else "32-bit DSP",
                        style = MaterialTheme.typography.labelSmall,
                        color = cs.onSurfaceVariant,
                    )
                    Text(
                        track.album,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                IconButton(onClick = {
                    MusicStore.nowPlayingTab =
                        if (MusicStore.nowPlayingTab == NowPlayingTab.SIGNAL) NowPlayingTab.COVER else NowPlayingTab.SIGNAL
                }) {
                    Icon(
                        Icons.Outlined.GraphicEq,
                        "訊號路徑",
                        tint = if (MusicStore.isBitPerfect) MusicMint else cs.primary,
                    )
                }
            }

            // Tab content
            Box(Modifier.weight(1f).fillMaxWidth()) {
                Crossfade(MusicStore.nowPlayingTab, label = "np-tab") { tab ->
                    when (tab) {
                        NowPlayingTab.COVER -> CoverTab(track, album)
                        NowPlayingTab.LYRICS -> LyricsTab(track, album)
                        NowPlayingTab.QUEUE -> QueueTab()
                        NowPlayingTab.SIGNAL -> SignalPathTab()
                        NowPlayingTab.EQ -> EqTab()
                    }
                }
            }

            // 5-Tab Pill Selector
            Row(
                Modifier
                    .fillMaxWidth()
                    .padding(top = 8.dp, bottom = 6.dp)
                    .clip(CircleShape)
                    .background(cs.surfaceContainer)
                    .padding(4.dp),
            ) {
                NowPlayingTab.entries.forEach { tab ->
                    val selected = tab == MusicStore.nowPlayingTab
                    Box(
                        Modifier
                            .weight(1f)
                            .clip(CircleShape)
                            .background(if (selected) cs.surfaceContainerHigh else Color.Transparent)
                            .clickable { MusicStore.nowPlayingTab = tab }
                            .padding(vertical = 8.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            tab.label,
                            style = MaterialTheme.typography.labelMedium,
                            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                            color = if (selected) cs.onSurface else cs.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun CoverTab(track: MusicTrack, album: MusicAlbum) {
    val cs = MaterialTheme.colorScheme
    val fav = MusicStore.isFavorite(track.id)

    Column(
        Modifier.fillMaxSize().padding(top = 8.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        // Large artwork
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            AlbumArtwork(
                album = album,
                modifier = Modifier.fillMaxWidth(0.86f).aspectRatio(1f),
                cornerRadius = 26.dp,
                large = true,
            )
        }

        Spacer(Modifier.height(14.dp))

        // Track info + Favorite
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(track.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(track.artist, style = MaterialTheme.typography.bodyLarge, color = cs.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            IconButton(onClick = { MusicStore.toggleFavorite(track.id) }) {
                Icon(
                    if (fav) Icons.Filled.Favorite else Icons.Outlined.FavoriteBorder,
                    "最愛",
                    tint = if (fav) cs.primary else cs.onSurfaceVariant,
                )
            }
        }

        // Clickable Bit-Perfect / Signal status pill
        Row(
            Modifier
                .padding(top = 8.dp, bottom = 14.dp)
                .clip(CircleShape)
                .background(if (MusicStore.isBitPerfect) MusicMint.copy(alpha = 0.14f) else cs.primaryContainer)
                .clickable { MusicStore.nowPlayingTab = NowPlayingTab.SIGNAL }
                .padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(Modifier.size(7.dp).clip(CircleShape).background(if (MusicStore.isBitPerfect) MusicMint else cs.primary))
            Text(
                buildString {
                    append(if (MusicStore.isBitPerfect) "Bit-Perfect" else "DSP Enhanced")
                    append(" · ${track.formatLabel}")
                    append(if (MusicStore.usbExclusiveEnabled) " · USB DAC" else " · System")
                },
                fontFamily = FontFamily.Monospace,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                color = if (MusicStore.isBitPerfect) MusicMint else cs.primary,
            )
        }

        // Interactive Waveform Seekbar
        val progress = (MusicStore.positionSec.toFloat() / track.durationSec.coerceAtLeast(1)).coerceIn(0f, 1f)
        WaveformSeekbar(
            peaks = track.peaks,
            progress = progress,
            onSeek = { frac -> MusicStore.seekTo((frac * track.durationSec).toInt()) },
            modifier = Modifier.fillMaxWidth().height(38.dp),
        )
        Row(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = 14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            Text(formatDuration(MusicStore.positionSec), fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = cs.onSurfaceVariant)
            Text(formatDuration(track.durationSec), fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = cs.onSurfaceVariant)
        }

        // Transport Controls with M3 Expressive Squircle Play/Pause
        Row(
            Modifier.fillMaxWidth().padding(bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            IconButton(onClick = { MusicStore.shuffle = !MusicStore.shuffle }) {
                Icon(Icons.Filled.Shuffle, "隨機", tint = if (MusicStore.shuffle) cs.primary else cs.onSurfaceVariant)
            }
            IconButton(onClick = { MusicStore.prev() }) {
                Icon(Icons.Filled.SkipPrevious, "上一首", Modifier.size(32.dp))
            }
            Box(
                Modifier
                    .size(64.dp)
                    .clip(RoundedCornerShape(22.dp))
                    .background(cs.primary)
                    .clickable { MusicStore.togglePlay() },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (MusicStore.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                    if (MusicStore.isPlaying) "暫停" else "播放",
                    Modifier.size(30.dp),
                    tint = cs.onPrimary,
                )
            }
            IconButton(onClick = { MusicStore.next() }) {
                Icon(Icons.Filled.SkipNext, "下一首", Modifier.size(32.dp))
            }
            IconButton(onClick = {
                MusicStore.repeatMode = when (MusicStore.repeatMode) {
                    RepeatMode.OFF -> RepeatMode.ALL
                    RepeatMode.ALL -> RepeatMode.ONE
                    RepeatMode.ONE -> RepeatMode.OFF
                }
            }) {
                Icon(
                    if (MusicStore.repeatMode == RepeatMode.ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat,
                    "重複",
                    tint = if (MusicStore.repeatMode != RepeatMode.OFF) cs.primary else cs.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
fun WaveformSeekbar(
    peaks: List<Float>,
    progress: Float,
    onSeek: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val activeColor = MaterialTheme.colorScheme.primary
    val idleColor = MaterialTheme.colorScheme.surfaceContainerHigh

    Canvas(
        modifier
            .pointerInput(Unit) {
                detectTapGestures { offset ->
                    if (size.width > 0) onSeek((offset.x / size.width).coerceIn(0f, 1f))
                }
            }
            .pointerInput(Unit) {
                detectHorizontalDragGestures { change, _ ->
                    change.consume()
                    if (size.width > 0) onSeek((change.position.x / size.width).coerceIn(0f, 1f))
                }
            },
    ) {
        if (peaks.isEmpty()) return@Canvas
        val gap = 3.dp.toPx()
        val barW = ((size.width - gap * (peaks.size - 1)) / peaks.size).coerceAtLeast(2f)
        val activeIndex = (progress * peaks.size).toInt()
        peaks.forEachIndexed { i, amp ->
            val h = (size.height * amp.coerceIn(0.16f, 1f))
            val x = i * (barW + gap)
            val y = (size.height - h) / 2f
            drawRoundRect(
                color = if (i <= activeIndex) activeColor else idleColor,
                topLeft = Offset(x, y),
                size = Size(barW, h),
                cornerRadius = CornerRadius(barW / 2f, barW / 2f),
            )
        }
    }
}

@Composable
private fun LyricsTab(track: MusicTrack, album: MusicAlbum) {
    val cs = MaterialTheme.colorScheme
    val lines = track.lrc
    val activeIdx = remember(MusicStore.positionSec, lines) {
        lines.indexOfLast { it.timeSec <= MusicStore.positionSec }.coerceAtLeast(0)
    }

    Column(Modifier.fillMaxSize().padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // Compact mini track header
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            AlbumArtwork(album, Modifier.size(40.dp), cornerRadius = 10.dp, showLabels = false)
            Column(Modifier.weight(1f)) {
                Text(track.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${track.artist} · ${track.formatLabel}", fontFamily = FontFamily.Monospace, fontSize = 10.5.sp, color = cs.onSurfaceVariant)
            }
            Box(
                Modifier
                    .size(34.dp)
                    .clip(CircleShape)
                    .background(cs.primary)
                    .clickable { MusicStore.togglePlay() },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (MusicStore.isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                    null,
                    Modifier.size(18.dp),
                    tint = cs.onPrimary,
                )
            }
        }

        if (lines.isEmpty()) {
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Outlined.Lyrics, null, Modifier.size(36.dp), tint = cs.outline)
                    Text("無歌詞", style = MaterialTheme.typography.titleSmall, color = cs.onSurfaceVariant)
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                itemsIndexed(lines) { i, line ->
                    val isActive = i == activeIdx
                    Column(
                        Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .clickable { MusicStore.seekTo(line.timeSec) }
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                    ) {
                        if (isActive) {
                            Box(
                                Modifier
                                    .padding(bottom = 5.dp)
                                    .clip(CircleShape)
                                    .background(cs.primaryContainer)
                                    .padding(horizontal = 8.dp, vertical = 2.dp),
                            ) {
                                Text(
                                    formatDuration(line.timeSec),
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    color = cs.primary,
                                )
                            }
                        }
                        Text(
                            line.text,
                            fontSize = if (isActive) 20.sp else 16.sp,
                            fontWeight = if (isActive) FontWeight.Bold else FontWeight.SemiBold,
                            lineHeight = if (isActive) 27.sp else 22.sp,
                            color = if (isActive) cs.onSurface else cs.onSurfaceVariant.copy(alpha = 0.55f),
                        )
                        if (!line.translation.isNullOrBlank()) {
                            Text(
                                line.translation,
                                style = MaterialTheme.typography.bodySmall,
                                color = if (isActive) cs.primary else cs.outline,
                                modifier = Modifier.padding(top = 3.dp),
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun QueueTab() {
    val cs = MaterialTheme.colorScheme
    val totalMin = MusicStore.queue.sumOf { it.durationSec } / 60

    Column(Modifier.fillMaxSize().padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text(
                "${MusicStore.queue.size} 首 · $totalMin 分鐘",
                style = MaterialTheme.typography.labelLarge,
                color = cs.primary,
                fontWeight = FontWeight.Bold,
            )
            if (MusicStore.gaplessEnabled) {
                Text("Gapless", fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = cs.onSurfaceVariant)
            }
        }

        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(bottom = 8.dp),
        ) {
            itemsIndexed(MusicStore.queue, key = { idx, t -> "${t.id}-$idx" }) { idx, track ->
                val active = track.id == MusicStore.currentTrack.id
                val album = MusicStore.albumFor(track)
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(18.dp))
                        .background(if (active) cs.primaryContainer else cs.surfaceContainer)
                        .clickable { MusicStore.playTrack(track) }
                        .padding(horizontal = 10.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    AlbumArtwork(album, Modifier.size(40.dp), cornerRadius = 10.dp, showLabels = false)
                    Column(Modifier.weight(1f)) {
                        Text(
                            track.title,
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.Bold,
                            color = if (active) cs.primary else cs.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            "${track.artist} · ${track.formatLabel}",
                            fontFamily = FontFamily.Monospace,
                            fontSize = 10.5.sp,
                            color = cs.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    IconButton(onClick = { MusicStore.moveQueueItem(idx, -1) }, enabled = idx > 0, modifier = Modifier.size(30.dp)) {
                        Icon(Icons.Filled.KeyboardArrowUp, "上移", Modifier.size(18.dp))
                    }
                    IconButton(
                        onClick = { MusicStore.moveQueueItem(idx, 1) },
                        enabled = idx < MusicStore.queue.lastIndex,
                        modifier = Modifier.size(30.dp),
                    ) {
                        Icon(Icons.Filled.KeyboardArrowDown, "下移", Modifier.size(18.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun SignalPathTab() {
    val cs = MaterialTheme.colorScheme
    val stages = MusicStore.signalStages()
    val bitPerfect = MusicStore.isBitPerfect

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 6.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // Live Bit-Perfect Banner
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(20.dp))
                .background(if (bitPerfect) MusicMint.copy(alpha = 0.14f) else cs.primaryContainer)
                .padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                Modifier
                    .size(40.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(if (bitPerfect) MusicMint.copy(alpha = 0.22f) else cs.primary.copy(alpha = 0.22f)),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    if (bitPerfect) Icons.Filled.Check else Icons.Filled.Tune,
                    null,
                    tint = if (bitPerfect) MusicMint else cs.primary,
                )
            }
            Column {
                Text(
                    if (bitPerfect) "Bit-Perfect" else "32-bit DSP",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.Bold,
                    color = if (bitPerfect) MusicMint else cs.primary,
                )
                Text(
                    if (bitPerfect) "${MusicStore.currentTrack.sampleRateLabel} 原始直出" else MusicStore.outputDevice,
                    style = MaterialTheme.typography.bodySmall,
                    color = cs.onSurfaceVariant,
                )
            }
        }

        // Pipeline stages with connectors
        Column {
            stages.forEachIndexed { i, stage ->
                val icon = when (i) {
                    0 -> Icons.Outlined.Dns
                    1 -> Icons.Outlined.Memory
                    2 -> Icons.Outlined.Tune
                    else -> Icons.Outlined.Usb
                }
                val iconTint = when (stage.tone) {
                    SignalTone.MINT -> MusicMint
                    SignalTone.PRIMARY -> cs.primary
                    SignalTone.MUTED -> cs.onSurfaceVariant
                }
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(18.dp))
                        .background(cs.surfaceContainer)
                        .padding(13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Box(
                        Modifier
                            .size(36.dp)
                            .clip(RoundedCornerShape(11.dp))
                            .background(if (stage.tone == SignalTone.MINT) MusicMint.copy(alpha = 0.14f) else cs.surfaceContainerHigh),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(icon, null, Modifier.size(19.dp), tint = iconTint)
                    }
                    Column(Modifier.weight(1f)) {
                        Text(stage.category, style = MaterialTheme.typography.labelSmall, color = cs.onSurfaceVariant)
                        Text(stage.title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
                        if (stage.detail.isNotEmpty()) {
                            Text(stage.detail, fontFamily = FontFamily.Monospace, fontSize = 10.5.sp, color = cs.onSurfaceVariant)
                        }
                    }
                }
                if (i < stages.lastIndex) {
                    Box(
                        Modifier
                            .padding(start = 30.dp)
                            .width(2.dp)
                            .height(12.dp)
                            .background((if (bitPerfect) MusicMint else cs.primary).copy(alpha = 0.45f)),
                    )
                }
            }
        }

        // Live USB Audio Exclusive toggle
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text("USB Audio 獨佔", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
            Switch(checked = MusicStore.usbExclusiveEnabled, onCheckedChange = { MusicStore.usbExclusiveEnabled = it })
        }
    }
}

@Composable
private fun EqTab() {
    val cs = MaterialTheme.colorScheme

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 6.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        // PEQ Master Header + Toggle
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Column {
                Text("參數 EQ", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Text(
                    "${MusicStore.activePresetName} · ${"%+.1f".format(MusicStore.preampDb)} dB",
                    fontFamily = FontFamily.Monospace,
                    fontSize = 10.5.sp,
                    color = cs.primary,
                )
            }
            Switch(checked = MusicStore.peqEnabled, onCheckedChange = { MusicStore.peqEnabled = it })
        }

        // AutoEQ Preset Chips
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            EqPresets.forEach { preset ->
                val selected = MusicStore.activePresetName == preset.name
                Box(
                    Modifier
                        .clip(CircleShape)
                        .background(if (selected) cs.primaryContainer else cs.surfaceContainer)
                        .clickable { MusicStore.applyPreset(preset) }
                        .padding(horizontal = 12.dp, vertical = 7.dp),
                ) {
                    Text(
                        preset.name,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                        color = if (selected) cs.primary else cs.onSurfaceVariant,
                    )
                }
            }
        }

        // Live Frequency Response Curve Canvas
        Box(
            Modifier
                .fillMaxWidth()
                .height(92.dp)
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .padding(horizontal = 14.dp, vertical = 10.dp),
        ) {
            val curveColor = if (MusicStore.peqEnabled) cs.primary else cs.outline
            val gains = MusicStore.bandGains.toList()
            Canvas(Modifier.fillMaxSize()) {
                val midY = size.height / 2f
                drawLine(Color.White.copy(alpha = 0.12f), Offset(0f, midY), Offset(size.width, midY), strokeWidth = 1.dp.toPx())
                drawLine(Color.White.copy(alpha = 0.05f), Offset(0f, size.height * 0.2f), Offset(size.width, size.height * 0.2f), strokeWidth = 1.dp.toPx())
                drawLine(Color.White.copy(alpha = 0.05f), Offset(0f, size.height * 0.8f), Offset(size.width, size.height * 0.8f), strokeWidth = 1.dp.toPx())

                val pts = gains.mapIndexed { idx, db ->
                    val x = size.width * (idx.toFloat() / (gains.lastIndex.coerceAtLeast(1)))
                    val y = midY - (db / 8f) * (size.height * 0.42f)
                    Offset(x, y)
                }
                if (pts.size >= 2) {
                    val path = Path().apply {
                        moveTo(pts.first().x, pts.first().y)
                        for (i in 0 until pts.lastIndex) {
                            val p0 = pts[i]
                            val p1 = pts[i + 1]
                            val cx = (p0.x + p1.x) / 2f
                            cubicTo(cx, p0.y, cx, p1.y, p1.x, p1.y)
                        }
                    }
                    val fillPath = Path().apply {
                        addPath(path)
                        lineTo(pts.last().x, size.height)
                        lineTo(pts.first().x, size.height)
                        close()
                    }
                    drawPath(fillPath, color = curveColor.copy(alpha = 0.15f))
                    drawPath(path, color = curveColor, style = Stroke(width = 2.5.dp.toPx(), cap = StrokeCap.Round))
                    pts.forEach { p -> drawCircle(curveColor, radius = 4.dp.toPx(), center = p) }
                }
            }
        }

        // 5-Band Sliders
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            EqBandLabels.forEachIndexed { idx, hz ->
                val gain = MusicStore.bandGains[idx]
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(hz, fontFamily = FontFamily.Monospace, fontSize = 11.sp, color = cs.onSurfaceVariant, modifier = Modifier.width(40.dp))
                    Slider(
                        value = gain,
                        onValueChange = { MusicStore.setBandGain(idx, it) },
                        valueRange = -8f..8f,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        "%+.1f".format(gain),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (MusicStore.peqEnabled) cs.primary else cs.onSurfaceVariant,
                        modifier = Modifier.width(38.dp),
                    )
                }
            }
        }

        // Audiophile DSP toggles: ReplayGain, Crossfeed, Gapless
        Row(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(18.dp))
                .background(cs.surfaceContainer)
                .clickable { MusicStore.cycleReplayGain() }
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text("ReplayGain", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
            Box(
                Modifier
                    .clip(CircleShape)
                    .background(if (MusicStore.replayGainMode != ReplayGainMode.OFF) cs.primaryContainer else cs.surfaceContainerHigh)
                    .padding(horizontal = 10.dp, vertical = 5.dp),
            ) {
                Text(
                    MusicStore.replayGainMode.label,
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.Bold,
                    color = if (MusicStore.replayGainMode != ReplayGainMode.OFF) cs.primary else cs.onSurfaceVariant,
                )
            }
        }

        DspToggleRow(
            title = "Crossfeed",
            checked = MusicStore.crossfeedEnabled,
            onCheckedChange = { MusicStore.crossfeedEnabled = it },
        )
        DspToggleRow(
            title = "Gapless",
            checked = MusicStore.gaplessEnabled,
            onCheckedChange = { MusicStore.gaplessEnabled = it },
        )
    }
}

@Composable
private fun DspToggleRow(title: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    val cs = MaterialTheme.colorScheme
    Row(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(cs.surfaceContainer)
            .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Bold)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
