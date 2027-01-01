"""Historical hosting client; deployment runs on GitHub-hosted Actions only."""
import json
import os
import re
import subprocess
import time
from hashlib import sha256
from urllib.request import urlopen


class Hosting:
    def __init__(self, cli, env_id):
        self.env_id = env_id
        self.seq = 0
        self.cli = cli

    def __enter__(self):
        if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
            raise RuntimeError('Hosting package operations require a GitHub-hosted Actions runner.')
        self.proc = subprocess.Popen(
            ['node', str(self.cli)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            env={k: v for k, v in os.environ.items() if k not in ('GH_TOKEN', 'GITHUB_TOKEN')},
            encoding='utf-8', text=True,
        )
        try:
            self._rpc('initialize', dict(protocolVersion='2025-03-26', capabilities={},
                                        clientInfo=dict(name='nmts-download', version='1')))
            self._rpc('notifications/initialized', {}, notify=True)
            auth = self._tool('auth', action='status')
            if auth.get('auth_status') != 'READY':
                raise RuntimeError('GitHub runner 的 CloudBase 授权不可用')
            if not auth.get('current_env_id'):
                self._tool('auth', action='set_env', envId=self.env_id)
                auth = self._tool('auth', action='status')
            if auth.get('current_env_id') != self.env_id:
                raise RuntimeError('当前绑定的环境与指定环境不符')
            cfg = self._tool('queryHosting', action='websiteConfig')['websiteConfig']
            if not cfg.get('accessUrlReachable') or not cfg.get('staticDomainRouteEnabled'):
                raise RuntimeError('静态托管默认域名不可用')
            self.url = 'https://' + cfg['CdnDomain'] + '/'
            return self
        except BaseException:
            self.__exit__()
            raise

    def __exit__(self, *_):
        self.proc.stdin.close()
        try:
            self.proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            self.proc.terminate()
            self.proc.wait()
        self.proc.stdout.close()

    def _rpc(self, method, params, notify=False):
        self.seq += 1
        message = dict(jsonrpc='2.0', method=method, params=params)
        if not notify:
            message['id'] = self.seq
        self.proc.stdin.write(json.dumps(message) + '\n')
        self.proc.stdin.flush()
        if notify:
            return
        for line in self.proc.stdout:
            if not line.startswith('{'):
                continue
            reply = json.loads(line)
            if reply.get('id') == self.seq:
                if 'error' in reply:
                    raise RuntimeError(f'MCP {method} error {reply["error"]["code"]}')
                return reply['result']
        raise RuntimeError('本地 CloudBase MCP 已退出')

    def _tool(self, name, **args):
        if name != 'auth':
            args['envId'] = self.env_id
        result = self._rpc('tools/call', dict(name=name, arguments=args))
        if result.get('isError'):
            raise RuntimeError(f'CloudBase {name}/{args["action"]} 调用失败，请检查登录或权限')
        obj = json.loads(result['content'][0]['text'])
        if name == 'auth' and obj.get('ok'):
            return obj
        if obj.get('success') is not True:
            raise RuntimeError(f'CloudBase {name}/{args["action"]} 未成功')
        return obj['data']

    def snapshot(self):
        """Record object identity so replacements are not treated as the original files."""
        objects = {}
        options = dict(action='findFiles', prefix='download/', maxKeys=1000)
        while True:
            page = self._tool('queryHosting', **options)
            for item in page['files']:
                objects[item['key']] = (item['ETag'], item['lastModified'])
            more = str(page['result']['IsTruncated']).lower()
            if more == 'false':
                return objects
            marker = page['result'].get('NextMarker')
            if more != 'true' or not marker or marker == options.get('marker'):
                raise RuntimeError('无法确认文件列表完整，停止部署')
            options['marker'] = marker

    def put(self, files):
        batch = [dict(localPath=str(path.resolve()), cloudPath=key) for key, path in files.items()]
        if batch:
            reply = self._tool('manageHosting', action='upload', files=batch)['result']
            if reply['successCount'] != len(batch) or reply['failedFiles']:
                raise RuntimeError('部分文件上传失败')

    def read(self, key):
        with urlopen(self.url + key, timeout=75) as response:
            if response.status != 200 or response.geturl() != self.url + key:
                raise RuntimeError(f'下载地址异常 {key}')
            return response.read()

    def check(self, key, expected):
        for attempt in range(3):
            try:
                if sha256(self.read(key)).digest() == expected:
                    return
            except OSError:
                if attempt == 2:
                    raise
            if attempt < 2:
                time.sleep(2)
        raise RuntimeError(f'回下载校验失败 {key}')

    def delete(self, key):
        if not re.fullmatch(
                r'download/v([0-9]+\.[0-9]+\.[0-9]+)/(?:index\.html|logo\.png|SHA256SUMS\.txt|'
                r'nmts-android-release\.apk|NMTS-unsigned-\1-[1-9][0-9]*\.ipa)', key):
            raise ValueError('只允许删除下载页面的单个已确认文件')
        self._tool('manageHosting', action='delete', cloudPath=key, isDir=False, confirm=True)
        time.sleep(0.2)
