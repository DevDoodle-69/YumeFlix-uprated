# OpenStream research for YumeFlix TV

Reference: https://github.com/Ivorisnoob/OpenStream
Commit inspected: 482cc8ac255bf964b3452caabb72518d86f0a632 (2026-12-30)
License: MIT, Copyright (c) 2026 Ivor.

OpenStream is a native Kotlin/Jetpack Compose Android app using Media3
ExoPlayer, a single-activity navigation model, StateFlow view models, Coil
image loading, parallel source checks with ranked results, and next-source
fallback. Its compact size comes mainly from native code, split delivery,
small caches, and avoiding a second UI runtime/native player payload.

YumeFlix TV does not copy OpenStream source in this build: the checkout was
flagged by an execution-risk check, so only the public README/license facts
above were used as architecture guidance. The existing YumeFlix TV flavor
keeps its own providers and player, with split-per-ABI APKs, Media3 primary
playback on TV, libVLC fallback, bounded image caches, explicit D-pad focus,
overscan-safe foreground, pinned wordmark, and an in-app stuck-flow refresh.
