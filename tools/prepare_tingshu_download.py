"""Verify the two GitHub release packages and render the static download page."""
import base64
import os
import re
from hashlib import sha256
from pathlib import Path
from string import Template


TOOLS = Path(__file__).resolve().parent
RELEASES = 'https://github.com/tangxl00/NMTS/releases'
APK = 'nmts-android-release.apk'


def _verified(asset, tag, packages):
    name = asset['name']
    size = asset.get('size')
    path = packages / name
    if (asset.get('state') != 'uploaded' or
            asset.get('browser_download_url') != f'{RELEASES}/download/{tag}/{name}' or
            type(size) is not int or size <= 0 or not path.is_file() or
            path.is_symlink() or path.stat().st_size != size):
        raise ValueError(f'安装包来源、状态或大小不符：{name}')
    data = path.read_bytes()
    digest = sha256(data).hexdigest()
    if len(data) != size or asset.get('digest') != f'sha256:{digest}':
        raise ValueError(f'安装包 SHA-256 或大小不符：{name}')
    return data, digest


def prepare(release: dict, packages: Path, dest: Path) -> str:
    """Create five files in an empty staging directory from releases/latest."""
    if os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        raise RuntimeError('Release packages may only be processed on GitHub-hosted Actions runners.')
    tag = release.get('tag_name')
    if (not isinstance(tag, str) or not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+', tag) or
            release.get('html_url') != f'{RELEASES}/tag/{tag}' or
            release.get('draft') is not False or release.get('prerelease') is not False or
            not release.get('published_at')):
        raise ValueError('只支持 tangxl00/NMTS 已发布的 vX.Y.Z 正式版')
    version = tag[1:]
    ipa_name = re.compile(rf'NMTS-unsigned-{re.escape(version)}-([1-9][0-9]*)\.ipa')
    assets = release['assets']
    apks = [a for a in assets if a['name'] == APK]
    ipas = [a for a in assets if ipa_name.fullmatch(a['name'])]
    if len(apks) != 1 or len(ipas) != 1:
        raise ValueError('正式版必须包含唯一的 Android APK 和同版本未签名 IPA')
    ipa = ipas[0]['name']
    build = ipa_name.fullmatch(ipa).group(1)
    android, apk_sha = _verified(apks[0], tag, packages)
    ios, ipa_sha = _verified(ipas[0], tag, packages)

    # The backup URL includes the tag, so an updated version changes the CSP hash.
    template = Template((TOOLS / 'download-template.html').read_text(encoding='utf-8'))
    html = template.safe_substitute(version=version, build=build, apk_sha=apk_sha, ipa_sha=ipa_sha)
    script = html.split('<script>')[1].split('</script>')[0]
    script_hash = base64.b64encode(sha256(script.encode()).digest()).decode('ascii')
    html = Template(html).substitute(script_hash=script_hash)
    sums = f'{apk_sha}  {APK}\r\n{ipa_sha}  {ipa}\r\n'
    logo = (TOOLS.parent / 'android_app/assets/logo.png').read_bytes()

    dest.mkdir(parents=True, exist_ok=True)
    if any(dest.iterdir()):
        raise ValueError('下载页暂存目录必须为空')
    (dest / APK).write_bytes(android)
    (dest / ipa).write_bytes(ios)
    (dest / 'logo.png').write_bytes(logo)
    (dest / 'SHA256SUMS.txt').write_bytes(sums.encode('ascii'))
    (dest / 'index.html').write_bytes(html.encode('utf-8'))
    return tag
