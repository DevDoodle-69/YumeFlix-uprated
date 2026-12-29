import 'package:flutter/foundation.dart';

import 'update_models.dart';

/// Set when a forced update (or below min-supported-version) is
/// known. Router redirects /player to /home while set, so movie/
/// series watching is blocked until the update installs.
final ValueNotifier<UpdateRelease?> forcedUpdatePending =
    ValueNotifier<UpdateRelease?>(null);

bool isForcedFor(UpdateRelease release, String currentVersion) =>
    release.forced ||
    (release.minSupportedVersion != null &&
        compareVersions(currentVersion, release.minSupportedVersion!) < 0);
