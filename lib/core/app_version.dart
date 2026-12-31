/// 兜底应用版本号（由 release 脚本随 pubspec.yaml 自动同步）；
/// 运行时优先使用原生安装包版本号与 `--dart-define=APP_VERSION`。
const String kFallbackAppVersion = '1.3.2';
const String kCompiledAppVersion = String.fromEnvironment('APP_VERSION');
const String kGithubOwner = 'xygodcyx';
const String kGithubRepo = 'your-cinema';
