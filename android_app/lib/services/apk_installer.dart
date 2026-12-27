import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'release_apk.dart';

/// v2.2.1：应用内直接下载并安装 APK，对齐「读书」UpdaterPlugin 的两步法。
///
/// 原生层在 MainActivity 注册 `tingyou/apk_installer` Channel：
/// - download 只尝试传入的线路，校验成功后返回 {path, size}；
/// - install(path) -> {installed} 或 {needPermission}（Android 8+ 引导授权未知来源）。
///
/// 仅 Android 支持；iOS（IPA 未签名）由调用方跳浏览器自签，不走本服务。
class ApkInstallResult {
  const ApkInstallResult({
    required this.installed,
    required this.needPermission,
    this.message,
  });

  /// 是否已拉起系统安装器。
  final bool installed;
  /// 是否需要用户先到设置页授权「安装未知应用」。
  final bool needPermission;
  final String? message;
}

class ApkInstaller {
  ApkInstaller._();

  static const MethodChannel _channel = MethodChannel('tingyou/apk_installer');

  /// 当前平台是否支持应用内直接安装（仅 Android）。
  static bool get isSupported => Platform.isAndroid;

  /// 正式发布产物仅含 arm64-v8a，预览包与不兼容设备不参与强制更新。
  static Future<bool> supportsOfficialRelease() async {
    if (!isSupported || const bool.fromEnvironment('TINGSHU_PREVIEW')) return false;
    return await _channel.invokeMethod<bool>('supportsOfficialRelease') ?? false;
  }

  /// 摘要只从原始正式包获取。指定单条线路时，原生下载器不能换到其他线路。
  static Future<({String path, int size})> download({
    required String directUrl,
    required List<String> urls,
    required String expectedVersion,
    int? expectedSize,
    String? sha256,
    String fileName = 'tingyou-update.apk',
  }) async {
    if (urls.isEmpty || expectedVersion.isEmpty) {
      throw PlatformException(code: 'MISSING_URL', message: '安装包信息不完整');
    }
    final digest = await ReleaseApk.resolveSha256(directUrl, expectedSize, sha256);
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'download',
      <String, dynamic>{
        'url': urls.first,
        'urls': urls,
        'fileName': fileName,
        'expectedVersion': expectedVersion,
        'expectedSize': ?expectedSize,
        'sha256': ?digest,
      },
    );
    if (res == null) {
      throw PlatformException(
        code: 'DOWNLOAD_FAILED',
        message: '下载返回为空',
      );
    }
    final path = res['path'] as String? ?? '';
    final size = (res['size'] as num?)?.toInt() ?? 0;
    if (path.isEmpty || size <= 0 || (expectedSize != null && size != expectedSize)) {
      throw PlatformException(
        code: 'INVALID_APK',
        message: '安装包不完整',
      );
    }
    return (path: path, size: size);
  }

  /// 拉起系统安装器。needPermission=true 表示已打开授权设置页，
  /// 用户返回后需再次调用 install。
  static Future<ApkInstallResult> install(String path, {required String expectedVersion}) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'install',
      <String, dynamic>{
        'path': path,
        'expectedVersion': expectedVersion,
      },
    );
    return ApkInstallResult(
      installed: res?['installed'] as bool? ?? false,
      needPermission: res?['needPermission'] as bool? ?? false,
      message: res?['message'] as String?,
    );
  }

  /// 是否已获得「安装未知应用」授权。
  static Future<bool> canInstallUnknownApps() async {
    final ok = await _channel.invokeMethod<bool>('canInstallUnknownApps');
    return ok ?? false;
  }

  /// 打开「安装未知应用」授权设置页。
  static Future<void> openInstallSettings() async {
    await _channel.invokeMethod<bool>('openInstallSettings');
  }
}
