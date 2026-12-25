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
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import androidx.media3.ui.SubtitleView

/**
 * YumeFlix 3.4.0 — native Media3 ExoPlayer engine for HLS.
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
 * DefaultLoadControl with a 50 s floor / 180 s ceiling, time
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
            onError(error.message ?: "ExoPlayer playback error")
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
        val selector = DefaultTrackSelector(context).apply {
            setParameters(
                buildUponParameters()
                    // Adaptive by measured bandwidth (DefaultBandwidthMeter
                    // below): good network climbs to the top rung, poor
                    // network settles on a sustainable one instead of
                    // buffering. The height ceiling is the device's.
                    .setMaxVideoSize(Int.MAX_VALUE, if (maxHeight > 0) maxHeight else Int.MAX_VALUE)
                    .setViewportSizeToPhysicalDisplaySize(context, true)
                    .build(),
            )
        }
        trackSelector = selector
        val loadControl = DefaultLoadControl.Builder()
            // min 50 s / max 180 s ahead, start after 2.5 s, resume
            // after 5 s of rebuffer. Time over bytes: the window is
            // measured in moments of film, exactly what the viewer
            // feels, and the byte cap keeps a 4K rung on a stick from
            // eating the heap.
            .setBufferDurationsMs(50_000, 180_000, 2_500, 5_000)
            .setPrioritizeTimeOverSizeThresholds(true)
            .setTargetBufferBytes(192 * 1024 * 1024)
            .build()
        val exo = ExoPlayer.Builder(context)
            .setTrackSelector(selector)
            .setLoadControl(loadControl)
            .setBandwidthMeter(DefaultBandwidthMeter.Builder(context).build())
            .setHandleAudioBecomingNoisy(true)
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
        exo.setPlaybackSpeed(1.0f)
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
        currentUri = uri
        currentHeaders = headers
        externalSubtitles.clear()
        hasRenderedFrame = false
        displayedPictures = 0
        lastReportedPosition = startPositionMs.coerceAtLeast(0L)
        if (surfaceView != null) exo.setVideoSurfaceView(surfaceView)
        if (surface != null) exo.setVideoSurface(surface)
        exo.setPlaybackSpeed(1.0f)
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
        val userAgent = headers.entries
            .firstOrNull { it.key.equals("User-Agent", ignoreCase = true) }?.value
        // Every header reaches the network here — Cookie, Referer,
        // Origin, custom — unlike libVLC, which can send only two.
        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(30_000)
            .apply {
                if (!userAgent.isNullOrBlank()) setUserAgent(userAgent)
                if (headers.isNotEmpty()) setDefaultRequestProperties(headers)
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
        val lower = uri.lowercase()
        return if (lower.contains(".m3u8") || lower.contains(".m3u")) {
            HlsMediaSource.Factory(httpFactory)
                // Chunkless preparation: start on the variant playlist
                // without waiting for segment discovery — first frame
                // sooner, background fill does the rest.
                .setAllowChunklessPreparation(true)
                .createMediaSource(item)
        } else {
            ProgressiveMediaSource.Factory(httpFactory).createMediaSource(item)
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
            val raw = player?.currentPosition?.coerceAtLeast(0L) ?: 0L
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
        player?.pause()
        player?.stop()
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
        const val TICK_MS = 500L
    }
}
