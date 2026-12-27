import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_meta.dart';
import '../services/required_update.dart';
import 'apk_update_actions.dart';
import 'update_layout.dart';

/// 代替整个应用导航栈，避免播放器、弹层或系统返回键绕过有效的强制升级。
class RequiredUpdateScreen extends StatefulWidget {
  const RequiredUpdateScreen({super.key, required this.update, required this.policy});

  final RequiredUpdate update;
  final UpdatePolicyController policy;

  @override
  State<RequiredUpdateScreen> createState() => _RequiredUpdateScreenState();
}

class _RequiredUpdateScreenState extends State<RequiredUpdateScreen>
    with WidgetsBindingObserver {
  bool _checking = false;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _scheduleChecks();
  }

  void _scheduleChecks() {
    _refreshTimer ??= Timer.periodic(
      const Duration(minutes: 10),
      (_) => unawaited(_check()),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleChecks();
      unawaited(_check());
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    await widget.policy.refresh();
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = UpdatePalette(context);
    final update = widget.update;
    return PopScope(
      canPop: false,
      child: UpdatePage(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(17),
                  child: Image.asset('assets/logo.png', width: 62, height: 62,
                      semanticLabel: AppMeta.name),
                ),
              ),
              const SizedBox(height: 23),
              Text('需要更新才能继续使用', style: colors.heading, textAlign: TextAlign.center),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 24,
                runSpacing: 4,
                children: [
                  Text('当前版本 ${AppMeta.version}', style: colors.body),
                  Text('新版本 ${update.version}', style: colors.body),
                ],
              ),
              if (update.minimum != update.version)
                Text('最低支持版本 ${update.minimum}', style: colors.body,
                    textAlign: TextAlign.center),
              const SizedBox(height: 15),
              Text('新版本已发布满 3 天，请更新后继续使用。', style: colors.body,
                  textAlign: TextAlign.center),
              const SizedBox(height: 24),
              ApkUpdateActions(
                version: update.version,
                directUrl: update.apkUrl,
                expectedSize: update.apkSize,
                sha256: update.apkSha256,
                isCurrent: () {
                  final current = widget.policy.requiredUpdate.value;
                  return current != null && current.apkUrl == update.apkUrl &&
                      current.apkSize == update.apkSize && current.apkSha256 == update.apkSha256;
                },
                checking: _checking,
                finalLabel: _checking ? '正在检查…' : '重新检查',
                onFinal: _checking ? null : _check,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
