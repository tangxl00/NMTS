"""Publish runner-rendered previews to a separate remote-only Git branch."""
import base64
import json
import os
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from PIL import Image

assert os.environ.get('GITHUB_ACTIONS') == 'true'
assert os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
repo = os.environ['GITHUB_REPOSITORY']
assert repo == 'tangxl00/NMTS'
source = os.environ['GITHUB_SHA']
branch = 'nmts-discover-preview'

def api(method, path, data=None):
    request = Request('https://api.github.com/repos/' + repo + path,
                      data=json.dumps(data).encode() if data is not None else None,
                      method=method, headers={
                          'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                          'Accept': 'application/vnd.github+json',
                          'Content-Type': 'application/json',
                          'X-GitHub-Api-Version': '2022-11-28',
                      })
    with urlopen(request, timeout=45) as response:
        return json.load(response)

try:
    head = api('GET', '/git/ref/heads/' + branch)['object']['sha']
except HTTPError as error:
    if error.code != 404:
        raise
    api('POST', '/git/refs', {'ref': 'refs/heads/' + branch, 'sha': source})
    head = source
tree = api('GET', '/git/commits/' + head)['tree']['sha']
files = sorted((Path(os.environ['RUNNER_TEMP']) / 'nmts-discover').glob('*.png'))
assert len(files) == 6, 'Expected light/dark, initial/menu/selected renders'
entries = []
for file in files:
    with Image.open(file) as image:
        assert image.size == (780, 1688), (file.name, image.size)
    blob = api('POST', '/git/blobs', {
        'content': base64.b64encode(file.read_bytes()).decode(), 'encoding': 'base64'})
    entries.append({'path': 'docs/discover/' + file.name, 'mode': '100644',
                    'type': 'blob', 'sha': blob['sha']})
readme = chr(10).join([
    '# NMTS 发现页实际组件预览', '',
    'Source commit: ' + source, '',
    '由实际 Flutter DiscoverScreen 在 GitHub 托管 runner 渲染；非真机截图。',
    '分类菜单参考朝夕听书发现页：单行彩色胶囊，点击直接下拉，当前选项带勾；选择文学等子分类后胶囊显示子分类名，切换其他父分类后原胶囊恢复父类名。五分类在窄屏可横滑，书籍三列宫格。',
    '参考实现：tangxl00/tingshu 的 225a74b0d39c19db4c6a5cb85e8287ef68939aca；沿用 NMTS 自己的分类与目录数据。',
    '使用实际页面组件与 CI 模拟目录元数据，非真实推荐书籍，不包含音频或个人书架数据。全部图像仅保留在 GitHub。', '',
    '| 浅色首屏 | 浅色下拉菜单 |', '| --- | --- |',
    '| ![](discover-light-top.png) | ![](discover-light-bottom.png) |', '',
    '| 深色首屏 | 深色下拉菜单 |', '| --- | --- |',
    '| ![](discover-dark-top.png) | ![](discover-dark-bottom.png) |', '',
    '| 浅色选中文学 | 深色选中文学 |', '| --- | --- |',
    '| ![](discover-light-selected.png) | ![](discover-dark-selected.png) |', '',
])
blob = api('POST', '/git/blobs', {'content': readme, 'encoding': 'utf-8'})
entries.append({'path': 'docs/discover/README.md', 'mode': '100644',
                'type': 'blob', 'sha': blob['sha']})
new_tree = api('POST', '/git/trees', {'base_tree': tree, 'tree': entries})['sha']
commit = api('POST', '/git/commits', {'message': 'Preview actual discovery UI at ' + source[:12],
             'tree': new_tree, 'parents': [head]})['sha']
api('PATCH', '/git/refs/heads/' + branch, {'sha': commit, 'force': False})
raw = 'https://raw.githubusercontent.com/' + repo + '/' + commit + '/docs/discover/'
summary = readme
for file in files:
    summary = summary.replace('(' + file.name + ')', '(' + raw + file.name + ')')
with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as output:
    output.write(summary)
print('DISCOVER_PREVIEW_COMMIT=' + commit)
print('DISCOVER_PREVIEW_URL=https://github.com/' + repo + '/blob/' + branch + '/docs/discover/README.md')
