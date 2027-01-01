"""Publish an NMTS release from a GitHub-hosted Actions runner only."""
import argparse
import json
import os
import re
import subprocess
import tempfile
from hashlib import sha256
from pathlib import Path

from prepare_tingshu_download import APK, RELEASES, prepare
from tingshu_hosting import Hosting

ENTRY = 'download/index.html'
TAG = re.compile(r'v(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}')


def version(tag):
    if not TAG.fullmatch(tag):
        raise ValueError('需要 vX.Y.Z 正式版本号')
    return tuple(map(int, tag[1:].split('.')))


def inventory(keys, tag, files):
    """Never roll back or mix two builds of the same version."""
    current = version(tag)
    older = set()
    for key in keys:
        parts = key.split('/')
        if len(parts) != 3 or parts[0] != 'download' or not TAG.fullmatch(parts[1]):
            continue
        _, other, name = parts
        if version(other) > current:
            raise ValueError(f'云端已有更高版本 {other}，停止发布')
        if other == tag and key not in files and name.lower().endswith(('.ipa', '.apk')):
            raise ValueError(f'同版本目录已有不同安装包 {key}')
        if other != tag and name == 'SHA256SUMS.txt':
            older.add(other)
    return sorted(older, key=version)


def cleanup_plan(host, snapshot, older):
    """Recognize a release by its two-package checksum file. Remove that file last."""
    plan = []
    for tag in older:
        prefix = f'download/{tag}/'
        sums = prefix + 'SHA256SUMS.txt'
        pattern = (rf'([0-9a-f]{{64}})  {re.escape(APK)}\r?\n'
                   rf'([0-9a-f]{{64}})  (NMTS-unsigned-{re.escape(tag[1:])}-[1-9][0-9]*\.ipa)\r?\n')
        match = re.fullmatch(pattern.encode('ascii'), host.read(sums))
        if not match:
            print('保留无法识别的校验清单及其目录', sums)
            continue
        apk_hash, ipa_hash, ipa_name = match.groups()
        index = prefix + 'index.html'
        if index in snapshot:
            page = host.read(index)
            if not all(item in page for item in (
                    f'{RELEASES}/tag/{tag}"'.encode(), apk_hash, ipa_hash, ipa_name, APK.encode())):
                print('保留无法识别的页面及其目录', index)
                continue
        # A retry after a partial cleanup may only find the checksum file.
        for key in (index, prefix + APK, prefix + ipa_name.decode(), prefix + 'logo.png', sums):
            if key in snapshot:
                plan.append(key)
    return plan


def landing(tag):
    version(tag)
    return (f'<!doctype html><html lang="zh-CN"><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width,initial-scale=1">'
            f'<meta name="robots" content="noindex,nofollow">'
            f'<meta http-equiv="refresh" content="0;url=./{tag}/">'
            f'<title>下载牛马听书</title><a href="./{tag}/">下载牛马听书 {tag}</a></html>\n').encode()


def publish(host, tag, folder, apply=False):
    prefix = f'download/{tag}/'
    initial = host.snapshot()
    files = {prefix + file.name: file for file in folder.iterdir()}
    older = inventory(initial, tag, files)
    old = cleanup_plan(host, initial, older)
    previous = None
    if ENTRY in initial:
        previous = host.read(ENTRY)
        target = re.search(rb'href="\./(v[0-9.]+)/"', previous)
        if not target or previous != landing(target[1].decode()) or version(target[1].decode()) > version(tag):
            raise RuntimeError('固定入口未知或指向较新版本，停止发布')
    html = prefix + 'index.html'
    entry = folder.parent / 'entry.html'
    entry.write_bytes(landing(tag))
    digest = {key: sha256(file.read_bytes()).digest() for key, file in files.items()}
    entry_sha = sha256(entry.read_bytes()).digest()
    print(f'{tag} → {host.url}download/，旧文件 {len(old)} 个')
    # A retry may complete a partial upload. Never replace a different build of the same tag.
    for key in files.keys() & initial.keys():
        host.check(key, digest[key])
    if not apply:
        print('只读预检。预计删除', old)
        return

    missing = {key: path for key, path in files.items() if key not in initial}
    page = missing.pop(html, None)
    host.put(missing)
    for key in missing:
        host.check(key, digest[key])
    if page:
        host.put({html: page})
        host.check(html, digest[html])
    host.check(prefix, digest[html])

    # Only replace our own stable index, and only after the versioned directory works.
    ready = host.snapshot()
    inventory(ready, tag, files)
    if not files.keys() <= ready.keys():
        raise RuntimeError('新版本缺少文件，保留旧版')
    if any(ready[key] != initial[key] for key in files.keys() & initial.keys()):
        raise RuntimeError('已核对的文件在上传期间发生变化，保留旧版')
    if initial.get(ENTRY) != ready.get(ENTRY):
        raise RuntimeError('固定入口在上传期间发生变化，保留旧版')
    changed = previous != entry.read_bytes()
    if changed:
        host.put({ENTRY: entry})
    try:
        host.check(ENTRY, entry_sha)
        host.check('download/', entry_sha)
    except Exception:
        # Do not overwrite an entry changed by another deployment.
        if changed and previous and host.read(ENTRY) == entry.read_bytes():
            entry.write_bytes(previous)
            host.put({ENTRY: entry})
            host.check(ENTRY, sha256(previous).digest())
            print('已恢复原固定入口')
        raise

    # Do not expand the original deletion plan to include files added during this run.
    confirmed = host.snapshot()
    inventory(confirmed, tag, files)
    if (ENTRY not in confirmed or any(ready[key] != confirmed.get(key) for key in files)
            or host.read(ENTRY) != entry.read_bytes()):
        raise RuntimeError('切换后文件不完整或有变动，保留旧版')
    if any(initial[key] != confirmed.get(key) for key in old):
        raise RuntimeError('旧版文件在上传期间有变动，停止清理')
    for key in old:
        host.delete(key)
        print('已删除', key)
    final = host.snapshot()
    if set(old) & final.keys() or not (files.keys() | {ENTRY}) <= final.keys():
        raise RuntimeError('文件清单复查失败，请重跑同一版')
    print('上传、校验和旧版清理完成', tag)


def main():
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise SystemExit('Package handling and deployment are restricted to GitHub hosted runners.')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('packages', type=Path, help='包含正式 APK 和 IPA 的目录')
    parser.add_argument('--env-id', required=True)
    parser.add_argument('--mcp', required=True, type=Path, help='GitHub 托管 runner 上 cloudbase-mcp 的 dist/cli.cjs')
    parser.add_argument('--gh', default='gh', help='已登录的 GitHub CLI')
    parser.add_argument('--apply', action='store_true', help='上传并自动清理已被替代的版本')
    args = parser.parse_args()
    response = subprocess.check_output([args.gh, 'api', 'repos/tangxl00/NMTS/releases/latest'])
    with tempfile.TemporaryDirectory(prefix='tingshu-') as tmp:
        folder = Path(tmp) / 'release'
        tag = prepare(json.loads(response), args.packages, folder)
        with Hosting(args.mcp, args.env_id) as host:
            publish(host, tag, folder, args.apply)


if __name__ == '__main__':
    main()
