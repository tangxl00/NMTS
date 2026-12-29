import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/apk_installer.dart';
import '../services/app_update.dart';
import '../services/browser.dart';
import 'update_layout.dart';

enum _Alternate { copy, browser }

/// 普通更新和强制更新使用相同的线路、验包和系统安装流程。
class ApkUpdateActions extends StatefulWidget {
  const ApkUpdateActions({
    super.key,
    required this.version,
    required this.directUrl,
    required this.expectedSize,
    required this.sha256,
    required this.finalLabel,
    required this.onFinal,
    this.isCurrent,
    this.checking = false,
  });

  final String? version;
  final String? directUrl;
  final int? expectedSize;
  final String? sha256;
  final String finalLabel;
  final VoidCallback? onFinal;
  final bool Function()? isCurrent;
  final bool checking;

  @override
  State<ApkUpdateActions> createState() => _ApkUpdateActionsState();
}

class _ApkUpdateActionsState extends State<ApkUpdateActions> {
  // null 代表自动。手动选择保存实际地址，避免刷新后索引落在其他线路上。
  String? _selected;
  bool _installing = false;
  String _message = '';

  @override
  void didUpdateWidget(ApkUpdateActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.directUrl != widget.directUrl || oldWidget.version != widget.version) {
      _selected = null;
      _message = '';
    }
  }

  void _status(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _install(List<String> candidates) async {
    if (_installing || widget.checking || candidates.isEmpty) return;
    final target = widget;
    final version = target.version!;
    final directUrl = target.directUrl!;
    final selected = _selected;
    final urls = selected == null ? candidates : [selected];
    bool current() => mounted &&
        widget.directUrl == directUrl && widget.version == version &&
        widget.expectedSize == target.expectedSize && widget.sha256 == target.sha256 &&
        (widget.isCurrent?.call() ?? true);
    if (!current()) return;
    setState(() {
      _installing = true;
      _message = '正在检查安装权限…';
    });
    const permission = '请允许安装未知应用，返回后再点立即更新。';
    try {
      final allowed = await ApkInstaller.canInstallUnknownApps();
      if (!current()) return;
      if (!allowed) {
        _status(permission);
        await ApkInstaller.openInstallSettings();
        return;
      }
      _status(selected == null && urls.length > 1
          ? '正在测速并下载安装包，线路异常时自动切换…'
          : '正在通过所选线路下载并校验安装包…');
      final download = await ApkInstaller.download(
        directUrl: directUrl,
        urls: urls,
        fileName: 'tingyou-update-$version.apk',
        expectedVersion: version,
        expectedSize: target.expectedSize,
        sha256: target.sha256,
      );
      if (!current()) return;
      _status('正在打开系统安装器…');
      final result = await ApkInstaller.install(download.path, expectedVersion: version);
      if (!current()) return;
      if (result.needPermission) {
        _status(permission);
      } else if (result.installed) {
        _status('请在系统安装界面确认更新。');
      } else {
        _status('无法打开安装器，请检查安装权限后重试。');
      }
    } on PlatformException catch (error) {
      if (!current()) return;
      _status(switch (error.code) {
        'INVALID_APK' => '安装包校验失败，已停止安装。请重新下载。',
        'INSTALL_FAILED' => '无法打开安装器，请检查安装权限后重试。',
        'DOWNLOAD_FAILED' => '下载或校验失败，请换一条线路重试。',
        _ => '更新未完成，请重试或使用备用下载。',
      });
    } catch (_) {
      if (current()) _status('更新未完成，请重试或使用备用下载。');
    } finally {
      if (mounted) {
        setState(() {
          _installing = false;
          if (!current()) _message = '';
        });
      }
    }
  }

  Future<void> _alternate() async {
    final url = widget.directUrl!;
    final link = _selected ?? url;
    final choice = await showModalBottomSheet<_Alternate>(
      context: context,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: const Text('复制下载链接'),
                subtitle: Text(Uri.parse(link).host),
                onTap: () => Navigator.pop(sheet, _Alternate.copy),
              ),
              ListTile(
                leading: const Icon(Icons.open_in_browser),
                title: const Text('GitHub 备用直链'),
                subtitle: const Text('在浏览器中下载，需自行核对安装包'),
                onTap: () => Navigator.pop(sheet, _Alternate.browser),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null || widget.directUrl != url ||
        !(widget.isCurrent?.call() ?? true)) {
      return;
    }
    if (choice == _Alternate.browser) {
      if (!await Browser.open(url)) _status('无法打开浏览器，请复制下载链接。');
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: link));
      _status('已复制下载链接。');
    } catch (_) {
      _status('复制失败，请重试。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = UpdatePalette(context);
    final candidates = DownloadMirrors.candidates(widget.directUrl);
    final ready = candidates.isNotEmpty && (widget.version?.isNotEmpty ?? false);
    final enabled = ready && !_installing && !widget.checking;
    Widget option(String title, String? url) {
      final active = _selected == url;
      return ChoiceChip(
        label: Text(title),
        selected: active,
        showCheckmark: false,
        selectedColor: UpdatePalette.blue,
        backgroundColor: colors.card,
        side: BorderSide.none,
        labelStyle: TextStyle(color: active ? Colors.white : colors.title, fontSize: 14),
        onSelected: enabled ? (_) => setState(() {
          _selected = url;
          _message = '';
        }) : null,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (ready && candidates.length > 1)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              option('自动测速', null),
              for (final (i, url) in candidates.indexed)
                option(
                  url == widget.directUrl
                      ? 'GitHub'
                      : url.startsWith(DownloadMirrors.backupPrefix)
                          ? '备用 gh-proxy.org'
                          : '加速 ${i + 1}',
                  url,
                ),
            ],
          ),
        if (!ready || _message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(ready ? _message : '安装包暂未就绪，请稍后重新检查。',
                  style: colors.body, textAlign: TextAlign.center),
            ),
          ),
        const SizedBox(height: 14),
        UpdateActions(
          primaryLabel: _installing ? '正在下载安装…' : '立即更新',
          onInstall: enabled ? () => _install(candidates) : null,
          onAlternate: ready && !_installing ? _alternate : null,
          finalLabel: widget.finalLabel,
          onFinal: widget.onFinal,
        ),
      ],
    );
  }
}
