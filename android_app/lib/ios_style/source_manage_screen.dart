import 'remote_sources.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'cloud_authorization_screen.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';

enum ProbeState { idle, checking, ok, unavailable }

class SourceManageScreen extends StatefulWidget {
  const SourceManageScreen({super.key});

  @override
  State<SourceManageScreen> createState() => _SourceManageScreenState();
}

class _SourceManageScreenState extends State<SourceManageScreen> {
  final Map<String, ProbeState> _probes = {};
  final Map<String, int> _latency = {};
  final Map<String, String> _probeErrors = {};
  bool _rejected = false;

  // v2.8.3（牛马听书）：仅保留喜马拉雅FM；导入为本地功能入口。
  static const _rows = <({String id, String name, String? note})>[
    (id: SourceRegistry.ximalayaFm, name: '喜马拉雅FM', note: '仅检测目录'),
    (
      id: SourceRegistry.importSource,
      name: '导入',
      note: '不参与搜索与检测'
    ),
  ];

  @override
  void initState() {
    super.initState();
    RemoteSources.revision.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _probeAll());
  }

  void _changed() => setState(() { _probes.clear(); _probeErrors.clear(); });
  @override
  void dispose() {
    RemoteSources.revision.removeListener(_changed);
    super.dispose();
  }

  bool _refreshing = false;
  bool _checking = false;

  Future<void> _refresh() async {
    if (_refreshing || _checking) return;
    setState(() => _refreshing = true);
    final ok = await RemoteSources.refresh();
    if (!mounted) return;
    setState(() => _refreshing = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok ? '已同步最新清单' : '清单同步失败，使用当前清单检测')),
    );
    await _probeAll();
  }

  Future<void> _probeAll() async {
    if (!mounted || _checking) return;
    final router = context.read<SourceRouter>();
    final targets = SourceRegistry.visible(RemoteSources.ordered(SourceRegistry.searchSources)).where(context.read<LocalStore>().isSourceEnabled);
    setState(() {
      _checking = true;
      for (final id in targets) {
        _probes[id] = ProbeState.checking;
        _probeErrors.remove(id);
      }
    });
    await Future.wait(targets.map((id) async {
      final started = DateTime.now().millisecondsSinceEpoch;
      // v2.3.2：瞬时抖动不再直接标红——失败后重试一次，
      // 两次都失败才判「不可用」，避免用户看到误报后反复手动点检测。
      var ok = false;
      String? errorMessage;
      final attempts = id == SourceRegistry.tingyou ? 1 : 2;
      for (var attempt = 0; attempt < attempts && !ok; attempt++) {
        try {
          if (id == SourceRegistry.tingyou) {
            await router.probeTingyou();
          } else {
            await router.discoverCategory(id, _probeCategory(id), page: 1)
                .timeout(const Duration(seconds: 10));
          }
          ok = true;
        } catch (error) {
          errorMessage = '$error';
          if (attempt + 1 < attempts) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        }
      }
      if (!mounted) return;
      setState(() {
        if (ok) {
          _probes[id] = ProbeState.ok;
          _latency[id] = DateTime.now().millisecondsSinceEpoch - started;
        } else {
          _probes[id] = ProbeState.unavailable;
          _probeErrors[id] = errorMessage ?? '云音源暂不可用，请稍后重试';
        }
      });
    }));
    if (mounted) setState(() => _checking = false);
  }

  String _probeCategory(String id) {
    if (id.startsWith('gw_')) return 'probe';
    switch (id) {
      case SourceRegistry.xmRss:
      case SourceRegistry.lizhiRss:
        return 'probe';
      case SourceRegistry.bili:
        return 'hot';
      case SourceRegistry.ytysxs:
        return 'yanqing'; // v2.0.2：本地索引分类，零网络——恒可用
      case SourceRegistry.qingting:
      case SourceRegistry.wuyuQingting:
        return '521'; // v2.0.13：站点分类 JSON 探测（小说）
      case SourceRegistry.tingyouQingting:
        return 'recommend'; // v2.3.9：teller 分离源显式列出，避免后续分类扩展时错配
      case SourceRegistry.ximalayaFm:
        return '3'; // 使用云端真实数字分类，避免无效分类被当成空结果成功。
      default:
        return 'recommend';
    }
  }

  Widget _badge(String id) {
    final state = _probes[id] ?? ProbeState.idle;
    switch (state) {
      case ProbeState.checking:
        return const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case ProbeState.ok:
        return Text(
          '${id == SourceRegistry.ximalayaFm ? "目录" : ""}${(_latency[id]??0)>2500?"较慢":"正常"} · ${_latency[id] ?? 0} ms',
          style: TextStyle(fontSize: 12, color: (_latency[id]??0)>2500?Colors.orange:Colors.green),
        );
      case ProbeState.unavailable:
        return const Text('不可用',
            style: TextStyle(fontSize: 12, color: Colors.red));
      case ProbeState.idle:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final version = RemoteSources.revision.value;
    final rows = version == 0 ? _rows : [
      for (final id in SourceRegistry.effectiveDiscover)
        (id:id,name:SourceRegistry.displayName(id),note:_rows.where((r)=>r.id==id).firstOrNull?.note),
      _rows.last,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('音源管理'),
      ),
      body: ListView(
        children: [
          ListTile(
            title: Text(version == 0 ? '内置音源清单' : '音源清单 v$version'),
            trailing: TextButton(
              onPressed: _refreshing || _checking ? null : _refresh,
              child: Text(_refreshing ? '刷新中…' : _checking ? '检测中…' : '刷新'),
            ),
          ),
          ListTile(
            title: const Text('云端授权'),
            subtitle: const Text('设置 NMTS 个人云端授权码'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _checking ? null : () async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const CloudAuthorizationScreen(),
                ),
              );
              if (mounted) await _probeAll();
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('选择搜索时使用的音源',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          // v2.3.1：音源管理页须按启动授权快照过滤，而非写死剔除 gatedSources。
          // 否则授权码解锁后这里仍永久隐藏唔语蜻蜓FM（与 iOS visible() 对齐）。
          for (final row in rows.where(
              (r) => SourceRegistry.visible([r.id]).contains(r.id)))
            ListTile(
              title: Wrap(crossAxisAlignment:WrapCrossAlignment.center,spacing:6,
                children: [
                  Text(row.name),
                  if (row.note != null) ...[
                    const SizedBox(width: 4),
                    Text('（${row.note}）',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],

                  _badge(row.id),
                ],
              ),
              subtitle:row.id==SourceRegistry.importSource?null:Text(_probeErrors[row.id] ?? switch(SourceRouter.lastSearchMs[row.id]){
                null=>'本次尚未搜索',-1=>'上次搜索不可用',final ms=>'上次搜索 $ms ms'
              }),
              trailing: Switch(
                value: row.id == SourceRegistry.importSource
                    ? true
                    : store.isSourceEnabled(row.id),
                onChanged: row.id == SourceRegistry.importSource
                    ? null
                    : (value) {
                        final ok =
                            store.setSourceEnabledGuarded(row.id, value);
                        setState(() => _rejected = !ok);
                        if (!ok) {
                          unawaited(Future<void>.delayed(
                              const Duration(seconds: 2), () {
                            if (mounted) setState(() => _rejected = false);
                          }));
                        }
                      },
              ),
            ),
          if (_rejected)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text('至少保留一个音源',
                  style: TextStyle(fontSize: 12, color: Colors.red)),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Text('点击「刷新」可同步清单并重新检测已启用的音源。',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
        ],
      ),
    );
  }
}
