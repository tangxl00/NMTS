import 'dart:async';

import 'package:flutter/material.dart';

import '../services/nmts_cloud.dart';
import 'tingyou_api.dart' show ApiException;
import 'ximalaya_api.dart';

class CloudAuthorizationScreen extends StatefulWidget {
  const CloudAuthorizationScreen({
    super.key,
    this.validateToken,
    this.serviceConfigured,
  });

  final Future<void> Function(String token)? validateToken;
  final bool? serviceConfigured;

  @override
  State<CloudAuthorizationScreen> createState() => _CloudAuthorizationScreenState();
}

class _CloudAuthorizationScreenState extends State<CloudAuthorizationScreen> {
  final _controller = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _hasSavedCode = false;
  bool _obscured = true;
  bool _isError = false;
  String _message = '';

  bool get _configured => widget.serviceConfigured ??
      NmtsCloud.endpoint('audio/v1/access') != null;
  bool get _canSave => !_loading && !_busy && _configured &&
      _controller.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    unawaited(_load());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      final saved = await NmtsCloudSession.read();
      if (mounted) setState(() => _hasSavedCode = saved != null);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = '无法读取已保存的云端授权码，请重试';
          _isError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _isError = false;
      _message = '正在验证个人云端授权并检查目录，请稍候…';
    });
    try {
      final code = NmtsCloudSession.normalize(_controller.text);
      final validate = widget.validateToken;
      if (validate != null) {
        await validate(code);
      } else {
        await XimalayaApi(tokenProvider: () async => code).probe();
      }
      await NmtsCloudSession.save(code);
      if (!mounted) return;
      _controller.clear();
      setState(() {
        _hasSavedCode = true;
        _isError = false;
        _message = '云端授权已验证并保存；具体章节仍由内容平台校验访问权限';
      });
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('授权验证成功'),
          content: const Text('个人云端授权已保存。可以返回音源页重试；具体章节仍由内容平台校验访问权限。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    } on FormatException catch (error) {
      _showError(error.message);
    } on ApiException catch (error) {
      _showError(error.message);
    } catch (_) {
      _showError('云端授权暂时无法保存，请稍后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    if (_loading || _busy) return;
    setState(() => _busy = true);
    try {
      await NmtsCloudSession.clear();
      if (!mounted) return;
      _controller.clear();
      setState(() {
        _hasSavedCode = false;
        _isError = false;
        _message = '云端授权码已清除';
      });
    } catch (_) {
      _showError('云端授权码清除失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _isError = true;
      _message = message;
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('云端授权')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text('牛马听书云端音源', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          const Text('公开内容无需授权码。使用受保护的云端服务时，填写管理员提供的「手机授权码」原文，不要填写 64 位摘要、Cookie 或目录检查专用码。保存前会验证个人接入权限和目录响应；这不代表已获得内容平台的播放权限。验证失败时保留原有授权。'),
          const SizedBox(height: 20),
          if (!_configured) ...[
            Text('此版本尚未配置云服务地址，请联系服务管理员。',
                style: TextStyle(color: colors.error)),
            const SizedBox(height: 16),
          ],
          Text(_loading ? '正在读取授权状态…' :
              _hasSavedCode ? '已保存个人云端授权码' : '尚未设置云端授权码'),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            enabled: !_loading && !_busy && _configured,
            obscureText: _obscured,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: _hasSavedCode ? '更换个人授权码' : '个人授权码',
              hintText: '粘贴完整的云端授权码',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _obscured ? '显示授权码' : '隐藏授权码',
                onPressed: () => setState(() => _obscured = !_obscured),
                icon: Icon(_obscured ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _canSave ? _save : null,
            child: Text(_busy ? '正在处理…' : '验证并保存'),
          ),
          if (_hasSavedCode)
            TextButton(
              onPressed: _loading || _busy ? null : _clear,
              child: const Text('清除云端授权码'),
            ),
          if (_message.isNotEmpty) ...[
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(_message, style: TextStyle(
                color: _isError ? colors.error : colors.primary,
              )),
            ),
          ],
          const SizedBox(height: 24),
          Text('授权码仅用于牛马听书云端音源。建议反馈中的旧网关授权入口与此处独立。',
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}
