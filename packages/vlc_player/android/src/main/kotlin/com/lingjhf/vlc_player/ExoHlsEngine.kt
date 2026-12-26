package com.lingjhf.vlc_player

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Surface
import android.view.SurfaceView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.database.StandaloneDatabaseProvider
import java.io.File
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.trackselection.AdaptiveTrackSelection
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import androidx.media3.ui.SubtitleView

/**
 * YumeFlix 3.4.3 — native Media3 ExoPlayer HLS fallback engine.
 * Primary playback is SkyStream's libVLC backend; this engine
 * only retries an HLS source libVLC cannot start or races on,
 * with SkyStream-sized read-ahead (180 s ceiling, 1 s start).
 *
 * Why a second engine: libVLC 3.0's HLS timestamp handling races on
 * spliced/discontinuous playlists (Rock Atlas / Lyra class sources):
 * scenes fast-forward, the timeline jumps backwards, the stream ends
 * before its duration — even with minutes buffered ahead. Three
 * releases of proxy/gate tuning (3.3.1-3.3.3) proved the buffer was
 * never the problem. ExoPlayer's HLS stack (the one every major
 * streaming service ships) handles discontinuities, PROGRAM-DATE-TIME
 * and variant switching natively, so HLS goes to it and libVLC keeps
 * direct files, torrents, MKV/HEVC and everything else it is good at.
 *
 * Buffering UX (the user's spec): load a few seconds, start, then
 * keep downloading the next moments silently in the background.
 * DefaultLoadControl with a 30 s floor / 120 s ceiling, time
 * prioritised over bytes: on a good network the ahead-window fills
 * to minutes; on a poor one the adaptive track selector drops to a
 * sustainable variant instead of stalling, and the window refills
 * behind it. No Dart-side gate, no buffering popup mid-playback —
 * a mid-playback rebuffer is reported as still-playing (see
 * [snapshotState]) so the overlay never flashes a spinner over a
 * film the viewer is watching.
 *
 * This class deliberately mirrors the snapshot/event contract of
 * [VlcPlayerPlatformView] so Dart, the controls overlay, panels,
 * PiP and progress tracking cannot tell the engines apart.
 */
internal class ExoHlsEngine(
    private val context: Context,
    private val onSnapshot: () -> Unit,
    private val onEnded: () -> Unit,
    private val onError: (String) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var player: ExoPlayer? = null
    private var trackSelector: DefaultTrackSelector? = null

    var isActive = false
        private set
    var hasRenderedFrame = false
        private set
    var displayedPictures = 0L
        private set
    var trackRevision = 0
        private set
    var videoWidth = 0
        private set
    var videoHeight = 0
        private set

    private var subtitleView: SubtitleView? = null
    private var currentUri: String? = null
    private var currentHeaders: Map<String, String> = emptyMap()
    private var maxHeight = 0
    private val externalSubtitles = mutableListOf<Uri>()

    // Monotonic position guard: ExoPlayer's position is already
    // monotonic in practice, but a discontinuity re-anchor can report
    // a small step backwards. The seek bar must never jump back on
    // its own — that was half the reported bug. Real seeks reset it.
    private var lastReportedPosition = 0L
    private var lastKnownPositionMs = 0L

    private val ticker = object : Runnable {
        override fun run() {
            if (!isActive) return
            onSnapshot()
            mainHandler.postDelayed(this, TICK_MS)
        }
    }

    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            when (playbackState) {
                Player.STATE_ENDED -> onEnded()
                Player.STATE_READY -> {
                    if (player?.playWhenReady == true) hasRenderedFrame = true
                }
                else -> Unit
            }
            onSnapshot()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (isPlaying) hasRenderedFrame = true
            onSnapshot()
        }

        override fun onPlayerError(error: PlaybackException) {
            // Genuine failure/EOF-before-duration: remember the exact
            // resume point, then clear the item cleanly so Dart's
            // fallback source opens on a fresh player state.
            lastKnownPositionMs = player?.currentPosition?.coerceAtLeast(0L)
                ?: lastKnownPositionMs
            player?.stop()
            player?.clearMediaItems()
            // 3.4.2: error.message alone is Media3's wrapper text
            // ("Unexpected runtime error") and hides the cause — on
            // device every CineHD HLS source failed with exactly that
            // and nothing diagnosable. Surface code + name + cause
            // class/message to the UI debug line and logcat in full.
            val cause = error.cause
            val detail = buildString {
                append("ExoPlayer error ")
                append(error.errorCode)
                append(" (")
                append(error.errorCodeName)
                append(")")
                if (cause != null) {
                    append(": ")
                    append(cause.javaClass.simpleName)
                    cause.message?.let { append(": ").append(it) }
                } else {
                    error.message?.let { append(": ").append(it) }
                }
            }
            android.util.Log.e("YumeFlixExo", detail, error)
            onError(detail)
            onSnapshot()
        }

        override fun onTracksChanged(tracks: androidx.media3.common.Tracks) {
            trackRevision++
            onSnapshot()
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            if (videoSize.width > 0 && videoSize.height > 0) {
                videoWidth = videoSize.width
                videoHeight = videoSize.height
            }
            onSnapshot()
        }

        override fun onCues(cueGroup: androidx.media3.common.text.CueGroup) {
            subtitleView?.setCues(cueGroup.cues)
        }

        override fun onPositionDiscontinuity(
            oldPosition: Player.PositionInfo,
            newPosition: Player.PositionInfo,
            reason: Int,
        ) {
            if (reason == Player.DISCONTINUITY_REASON_SEEK) {
                lastReportedPosition = newPosition.positionMs.coerceAtLeast(0L)
            }
            onSnapshot()
        }
    }

    private fun ensurePlayer(): ExoPlayer {
        player?.let { return it }
        // AdaptiveTrackSelection + DefaultBandwidthMeter (below):
        // resolution follows live measured bandwidth, stepping down
        // smoothly on slow links instead of stalling. (3.4.1: the
        // setViewportSizeToPhysicalDisplaySize(context, ...) call was
        // the CI Kotlin error at this line — removed; max-height cap
        // below is the ceiling that matters.)
        val selector = DefaultTrackSelector(context, AdaptiveTrackSelection.Factory()).apply {
            setParameters(
                buildUponParameters()
                    .setMaxVideoSize(Int.MAX_VALUE, if (maxHeight > 0) maxHeight else Int.MAX_VALUE)
                    .build(),
            )
        }
        trackSelector = selector
        val loadControl = DefaultLoadControl.Builder()
            // User spec 3.4.1: 30 s floor / 120 s ceiling downloaded
            // ahead in the background, start after 4 s, resume after
            // 8 s of rebuffer, time prioritised over bytes so audio
            // and video stay locked together.
            .setBufferDurationsMs(30_000, 180_000, 1_000, 3_000)
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()
        val exo = ExoPlayer.Builder(context)
            .setTrackSelector(selector)
            .setLoadControl(loadControl)
            .setBandwidthMeter(
                DefaultBandwidthMeter.Builder(context)
                    .setResetOnNetworkTypeChange(true)
                    .build(),
            )
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        exo.addListener(listener)
        exo.setVideoFrameMetadataListener { _, _, _, _ ->
            displayedPictures++
            if (!hasRenderedFrame) {
                hasRenderedFrame = true
                onSnapshot()
            }
        }
        // Speed is the viewer's, never the engine's: no catch-up
        // racing exists in this stack, and 1.0 is pinned at open.
        exo.playbackParameters = PlaybackParameters(1.0f)
        player = exo
        return exo
    }

    fun attachSubtitleView(view: SubtitleView?) {
        subtitleView = view
        if (view == null) return
        // Match the app's subtitle look: white on translucent black,
        // bottom-centred, sized to the view.
        view.setStyle(
            androidx.media3.ui.CaptionStyleCompat(
                android.graphics.Color.WHITE,
                android.graphics.Color.argb(160, 0, 0, 0),
                android.graphics.Color.TRANSPARENT,
                androidx.media3.ui.CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW,
                android.graphics.Color.BLACK,
                null,
            ),
        )
        view.setFractionalTextSize(0.0533f)
        view.setBottomPaddingFraction(0.08f)
    }

    fun setSurfaceView(surfaceView: SurfaceView?) {
        player?.setVideoSurfaceView(surfaceView)
    }

    fun setSurface(surface: Surface?) {
        player?.setVideoSurface(surface)
    }

    fun open(
        uri: String,
        headers: Map<String, String>,
        maxHeight: Int,
        startPositionMs: Long,
        autoPlay: Boolean,
        surfaceView: SurfaceView?,
        surface: Surface?,
    ) {
        val exo = ensurePlayer()
        this.maxHeight = maxHeight
        if (maxHeight > 0) {
            trackSelector?.setParameters(
                trackSelector!!.buildUponParameters()
                    .setMaxVideoSize(Int.MAX_VALUE, maxHeight)
                    .build(),
            )
        }
        // No repeated prepare(): re-opening the same stream at the
        // same position (rebuilds, progress timers) is a no-op.
        // seekTo() is called only from explicit user scrub / resume.
        if (currentUri == uri && currentHeaders == headers &&
            (exo.playbackState == Player.STATE_READY ||
                exo.playbackState == Player.STATE_BUFFERING) &&
            kotlin.math.abs(exo.currentPosition - startPositionMs) < 1_000L
        ) {
            exo.playWhenReady = autoPlay
            isActive = true
            onSnapshot()
            return
        }
        currentUri = uri
        currentHeaders = headers
        externalSubtitles.clear()
        hasRenderedFrame = false
        displayedPictures = 0
        lastReportedPosition = startPositionMs.coerceAtLeast(0L)
        if (surfaceView != null) exo.setVideoSurfaceView(surfaceView)
        if (surface != null) exo.setVideoSurface(surface)
        // Speed locked 1.0 on every open/source switch; only the
        // viewer's explicit speed-menu choice (setSpeed) changes it.
        exo.playbackParameters = PlaybackParameters(1.0f)
        exo.setMediaSource(buildSource(uri, headers, emptyList()), startPositionMs.coerceAtLeast(0L))
        exo.prepare()
        exo.playWhenReady = autoPlay
        isActive = true
        mainHandler.removeCallbacks(ticker)
        mainHandler.postDelayed(ticker, TICK_MS)
        onSnapshot()
    }

    private fun buildSource(
        uri: String,
        headers: Map<String, String>,
        subtitles: List<Uri>,
    ): MediaSource {
        // 3.4.2: plugin headers are untrusted input. HttpURLConnection
        // throws IllegalArgumentException for restricted names (Host,
        // Content-Length, Connection, Accept-Encoding, Range…) and
        // for CR/LF or non-ASCII values — inside ExoPlayer's loader
        // that surfaces as the opaque "Unexpected runtime error" on
        // every source from that provider, which is exactly what
        // CineHD did on device. Drop anything the transport would
        // reject; Cookie/Referer/Origin/custom identity headers —
        // the ones CDNs actually check — all pass through.
        val safeHeaders = headers.filter { (name, value) ->
            name.isNotBlank() &&
                value.isNotBlank() &&
                name.lowercase() !in RESTRICTED_HEADERS &&
                name.none { it.code < 33 || it.code > 126 || it == ':' } &&
                value.none { it == '\r' || it == '\n' || it.code > 255 }
        }
        val userAgent = safeHeaders.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }?.value
        // Every safe header reaches the network here — Cookie,
        // Referer, Origin, custom — unlike libVLC, which sends two.
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .apply {
                if (!userAgent.isNullOrBlank()) setUserAgent(userAgent)
                // User-Agent rides setUserAgent only: also naming it
                // in default properties makes DefaultHttpDataSource
                // set it twice on some Media3 lines.
                val rest = safeHeaders.filterKeys {
                    !it.equals("User-Agent", ignoreCase = true)
                }
                if (rest.isNotEmpty()) setDefaultRequestProperties(rest)
            }
        val itemBuilder = MediaItem.Builder().setUri(uri)
        if (subtitles.isNotEmpty()) {
            itemBuilder.setSubtitleConfigurations(
                subtitles.map { sub ->
                    MediaItem.SubtitleConfiguration.Builder(sub)
                        .setMimeType(subtitleMimeType(sub.toString()))
                        .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                        .build()
                },
            )
        }
        val item = itemBuilder.build()
        // CacheDataSource + persistent SimpleCache (768 MB LRU):
        // segments already loaded play instantly on seek-back /
        // episode re-open; cache errors fall through to network.
        // 3.4.2: cache init itself must never kill playback — a
        // locked/corrupt cache directory (or its SQLite database)
        // degrades to plain HTTP, it does not fail the source.
        val cache = runCatching { sharedCache(context) }
            .onFailure {
                android.util.Log.e(
                    "YumeFlixExo",
                    "SimpleCache init failed, playing uncached",
                    it,
                )
            }
            .getOrNull()
        val upstream: androidx.media3.datasource.DataSource.Factory =
            if (cache == null) {
                httpFactory
            } else {
                CacheDataSource.Factory()
                    .setCache(cache)
                    .setUpstreamDataSourceFactory(httpFactory)
                    .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
            }
        val cacheFactory = upstream
        val lower = uri.lowercase()
        return if (lower.contains(".m3u8") || lower.contains(".m3u")) {
            HlsMediaSource.Factory(cacheFactory)
                // Chunkless preparation: start on the variant playlist
                // without waiting for segment discovery — first frame
                // sooner, background fill does the rest.
                .setAllowChunklessPreparation(true)
                // Transient segment drops retry in-engine (6) instead
                // of erroring / jumping to the end of the episode.
                .setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy(6))
                .createMediaSource(item)
        } else {
            ProgressiveMediaSource.Factory(cacheFactory)
                .setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy(6))
                .createMediaSource(item)
        }
    }

    private fun subtitleMimeType(url: String): String {
        val path = url.lowercase().substringBefore('?')
        return when {
            path.endsWith(".vtt") -> MimeTypes.TEXT_VTT
            path.endsWith(".ass") || path.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            path.endsWith(".ttml") || path.endsWith(".xml") -> MimeTypes.APPLICATION_TTML
            else -> MimeTypes.APPLICATION_SUBRIP
        }
    }

    fun play() {
        player?.playWhenReady = true
        onSnapshot()
    }

    fun pause() {
        player?.playWhenReady = false
        onSnapshot()
    }

    fun stop() {
        player?.pause()
        player?.stop()
        mainHandler.removeCallbacks(ticker)
        onSnapshot()
    }

    fun seekTo(positionMs: Long) {
        lastReportedPosition = positionMs.coerceAtLeast(0L)
        player?.seekTo(lastReportedPosition)
        onSnapshot()
    }

    fun setVolume(volume: Int) {
        // ExoPlayer volume is 0..1; libVLC's 200% boost has no
        // equivalent here and clamps to full.
        player?.volume = (volume.coerceIn(0, 100)) / 100f
    }

    fun setSpeed(speed: Float) {
        player?.setPlaybackSpeed(speed)
        onSnapshot()
    }

    fun addSubtitle(uri: String): Boolean {
        val exo = player ?: return false
        val mediaUri = currentUri ?: return false
        externalSubtitles.add(Uri.parse(uri))
        // Rebuild the source with the side-car attached, preserving
        // position and play state. ExoPlayer merges it into the
        // track list as an ordinary text track.
        val position = exo.currentPosition.coerceAtLeast(0L)
        val wasPlaying = exo.playWhenReady
        exo.setMediaSource(
            buildSource(mediaUri, currentHeaders, externalSubtitles.toList()),
            position,
        )
        exo.prepare()
        exo.playWhenReady = wasPlaying
        trackRevision++
        onSnapshot()
        return true
    }

    /** Track list for one type, ids are stable indices into it. */
    fun tracksOfType(type: Int): List<Map<String, Any?>> {
        val exo = player ?: return emptyList()
        val result = mutableListOf<Map<String, Any?>>()
        var id = 0
        for (group in exo.currentTracks.groups) {
            if (group.type != type) continue
            for (i in 0 until group.length) {
                val format = group.getTrackFormat(i)
                result.add(
                    mapOf(
                        "id" to id++,
                        "name" to (format.label ?: format.language ?: "Track $id"),
                        "language" to format.language,
                    ),
                )
            }
        }
        return result
    }

    fun selectTrack(type: Int, id: Int): Boolean {
        val exo = player ?: return false
        var index = 0
        for (group in exo.currentTracks.groups) {
            if (group.type != type) continue
            for (i in 0 until group.length) {
                if (index == id) {
                    exo.trackSelectionParameters = exo.trackSelectionParameters
                        .buildUpon()
                        .setTrackTypeDisabled(type, false)
                        .setOverrideForType(
                            TrackSelectionOverride(group.mediaTrackGroup, i),
                        )
                        .build()
                    onSnapshot()
                    return true
                }
                index++
            }
        }
        return false
    }

    fun disableTextTracks() {
        val exo = player ?: return
        exo.trackSelectionParameters = exo.trackSelectionParameters
            .buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        onSnapshot()
    }

    fun selectedTrackId(type: Int): Int {
        val exo = player ?: return -1
        var index = 0
        for (group in exo.currentTracks.groups) {
            if (group.type != type) continue
            for (i in 0 until group.length) {
                if (group.isTrackSelected(i)) return index
                index++
            }
        }
        return -1
    }

    val positionMs: Long
        get() {
            val exo = player
            if (exo == null || exo.playbackState == Player.STATE_IDLE) {
                return lastKnownPositionMs
            }
            val raw = exo.currentPosition.coerceAtLeast(0L)
            lastKnownPositionMs = raw
            // Small backwards steps are discontinuity re-anchors, not
            // seeks: hold the reported position until playback passes
            // it again. A real seek resets lastReportedPosition.
            if (raw < lastReportedPosition && lastReportedPosition - raw < 2_000L) {
                return lastReportedPosition
            }
            lastReportedPosition = raw
            return raw
        }

    val durationMs: Long
        get() {
            val d = player?.duration ?: C.TIME_UNSET
            return if (d == C.TIME_UNSET || d < 0) 0L else d
        }

    val bufferedAheadMs: Long
        get() {
            val exo = player ?: return 0L
            return (exo.bufferedPosition - exo.currentPosition).coerceAtLeast(0L)
        }

    val isPlaying: Boolean get() = player?.isPlaying == true
    val playWhenReady: Boolean get() = player?.playWhenReady == true
    val playbackSpeed: Float get() = player?.playbackParameters?.speed ?: 1.0f
    val isSeekable: Boolean get() = player?.isCurrentMediaItemSeekable == true
    val isLive: Boolean get() = player?.isCurrentMediaItemLive == true

    /**
     * Snapshot state in the Dart contract's vocabulary. Mid-playback
     * rebuffering reports "playing": the film is the viewer's, the
     * background fill is ours, and a spinner popup over a playing
     * episode is exactly what the user asked to never see again.
     * Buffering only shows before the first frame.
     */
    fun snapshotState(): String {
        val exo = player ?: return "idle"
        return when (exo.playbackState) {
            Player.STATE_IDLE -> "idle"
            Player.STATE_ENDED -> "ended"
            Player.STATE_BUFFERING ->
                if (hasRenderedFrame && exo.playWhenReady) "playing" else "buffering"
            Player.STATE_READY ->
                if (exo.playWhenReady) "playing" else "paused"
            else -> "idle"
        }
    }

    fun mediaInfo(): Map<String, Any?> {
        val exo = player
        val video = mutableListOf<Map<String, Any?>>()
        val audio = mutableListOf<Map<String, Any?>>()
        val text = mutableListOf<Map<String, Any?>>()
        if (exo != null) {
            for (group in exo.currentTracks.groups) {
                for (i in 0 until group.length) {
                    val f = group.getTrackFormat(i)
                    val info = mapOf<String, Any?>(
                        "type" to when (group.type) {
                            C.TRACK_TYPE_VIDEO -> "video"
                            C.TRACK_TYPE_AUDIO -> "audio"
                            C.TRACK_TYPE_TEXT -> "subtitle"
                            else -> "unknown"
                        },
                        "codec" to f.codecs,
                        "language" to f.language,
                        "bitrate" to f.bitrate.takeIf { it > 0 },
                        "width" to f.width.takeIf { it > 0 },
                        "height" to f.height.takeIf { it > 0 },
                        "channels" to f.channelCount.takeIf { it > 0 },
                        "sampleRate" to f.sampleRate.takeIf { it > 0 },
                    )
                    when (group.type) {
                        C.TRACK_TYPE_VIDEO -> video.add(info)
                        C.TRACK_TYPE_AUDIO -> audio.add(info)
                        C.TRACK_TYPE_TEXT -> text.add(info)
                    }
                }
            }
        }
        return mapOf(
            "title" to null,
            "artist" to null,
            "album" to null,
            "duration" to durationMs,
            "videoTracks" to video,
            "audioTracks" to audio,
            "subtitleTracks" to text,
        )
    }

    fun deactivate() {
        isActive = false
        mainHandler.removeCallbacks(ticker)
        lastKnownPositionMs = player?.currentPosition?.coerceAtLeast(0L)
            ?: lastKnownPositionMs
        player?.pause()
        player?.stop()
        player?.clearMediaItems()
        currentUri = null
        player?.clearVideoSurface()
        subtitleView?.setCues(emptyList())
    }

    fun release() {
        deactivate()
        player?.removeListener(listener)
        player?.release()
        player = null
    }

    private companion object {
        // Header names HttpURLConnection reserves or the HLS stack
        // sets itself; a plugin supplying one must not reach the
        // transport (see buildSource).
        val RESTRICTED_HEADERS = setOf(
            "host",
            "content-length",
            "content-type",
            "connection",
            "accept-encoding",
            "range",
            "transfer-encoding",
            "expect",
            "keep-alive",
            "te",
            "trailer",
            "upgrade",
            "via",
            "warning",
        )

        const val TICK_MS = 500L
        const val CACHE_BYTES = 768L * 1024 * 1024

        @Volatile private var cache: SimpleCache? = null

        /** One process-wide cache; SimpleCache locks its directory. */
        fun sharedCache(context: Context): SimpleCache =
            cache ?: synchronized(this) {
                cache ?: SimpleCache(
                    File(context.cacheDir, "exo_hls_cache"),
                    LeastRecentlyUsedCacheEvictor(CACHE_BYTES),
                    StandaloneDatabaseProvider(context),
                ).also { cache = it }
            }
    }
}
