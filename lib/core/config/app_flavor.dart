/// Compile-time product flavor. The TV APK is built with
/// --dart-define=YUMEFLIX_TV_ONLY=true and the Android `tv` flavor.
const bool kTvOnly = bool.fromEnvironment('YUMEFLIX_TV_ONLY');
const String kAppDisplayName = kTvOnly ? 'YumeFlix TV' : 'YumeFlix';
