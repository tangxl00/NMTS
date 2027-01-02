"""GitHub-hosted Linux HTTP reference only; no installation package requests."""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

LIMIT = 2 * 1024 * 1024
GITHUB = 'https://api.github.com/repos/tangxl00/NMTS/releases/latest'
MIRROR = 'https://gh-proxy.com/' + GITHUB
EXPECTED_TAG = 'v1.0.4'
EXPECTED_IPA = 'NMTS-unsigned-1.0.4-5.ipa'


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def emit(fields):
    print(json.dumps(fields, ensure_ascii=False, sort_keys=True), flush=True)


def summary(text):
    path = os.environ.get('GITHUB_STEP_SUMMARY')
    if path:
        with open(path, 'a', encoding='utf-8') as output:
            output.write(text + '\n')


def probe(name, url, ordinary, redirects):
    started = time.monotonic()
    fields = {
        'source': name, 'ordinary_candidate_in_1_0_3': ordinary,
        'transport': 'Python urllib on GitHub-hosted Linux; not URLSession or the user device',
    }
    request = urllib.request.Request(url, headers={
        'Accept': 'application/vnd.github+json', 'User-Agent': 'NMTS/1.0.3',
    })
    opener = urllib.request.build_opener() if redirects else urllib.request.build_opener(NoRedirect())
    try:
        try:
            response = opener.open(request, timeout=10)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            fields['status'] = response.code
            fields['final_url'] = response.geturl()
            for header in ['Content-Type', 'X-Cache', 'X-Cache-Age', 'X-RateLimit-Remaining', 'Date']:
                fields[header.lower()] = response.headers.get(header, '')
            data = response.read(LIMIT + 1)
        fields['elapsed_seconds'] = round(time.monotonic() - started, 3)
        fields['bytes_read'] = len(data)
        if len(data) > LIMIT:
            fields['error'] = 'JSON metadata exceeded 2 MiB limit'
            fields['usable_expected_release'] = False
            emit(fields)
            summary(f"- {name}: HTTP {fields['status']}; response exceeded metadata size bound.")
            return False
        try:
            metadata = json.loads(data)
        except (ValueError, UnicodeError):
            metadata = None
        if not isinstance(metadata, dict):
            fields['json_object'] = False
            fields['usable_expected_release'] = False
            emit(fields)
            summary(f"- {name}: HTTP {fields['status']}; no usable JSON release object.")
            return False
        fields['json_object'] = True
        for key in ['tag_name', 'draft', 'prerelease']:
            fields[key] = metadata.get(key)
        assets = metadata.get('assets', [])
        if not isinstance(assets, list):
            assets = []
        fields['assets'] = [
            {key: asset.get(key) for key in ['name', 'size', 'state', 'digest']}
            for asset in assets if isinstance(asset, dict)
        ]
        ipa = next((asset for asset in fields['assets'] if asset.get('name') == EXPECTED_IPA), None)
        has_ipa = ipa is not None and ipa.get('state') == 'uploaded' and isinstance(ipa.get('size'), int) and ipa['size'] > 0
        usable = (200 <= fields['status'] < 300 and metadata.get('tag_name') == EXPECTED_TAG
                  and metadata.get('draft') is False and metadata.get('prerelease') is False and has_ipa)
        fields['expected_ipa_present'] = has_ipa
        fields['usable_expected_release'] = usable
        emit(fields)
        summary(f"- {name}: HTTP {fields['status']}; expected 1.0.4 IPA metadata usable: {usable}; ordinary 1.0.3 candidate: {ordinary}.")
        return usable
    except (urllib.error.URLError, TimeoutError, OSError) as error:
        fields['elapsed_seconds'] = round(time.monotonic() - started, 3)
        fields['error_type'] = type(error).__name__
        fields['error_code'] = getattr(error, 'errno', None)
        fields['error_description'] = ' '.join(str(error).split())[:240]
        emit(fields)
        summary(f"- {name}: HTTP request failed ({type(error).__name__}).")
        return False


def main():
    if os.environ.get('GITHUB_REPOSITORY') != 'tangxl00/NMTS' or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted':
        emit({'error': 'Run only on GitHub hosted NMTS runners'})
        return 2
    summary('## Linux HTTP metadata comparison')
    summary('Diagnostic commit: ' + os.environ.get('GITHUB_SHA', 'unavailable'))
    summary('Python urllib on a GitHub hosted Linux runner is an HTTP reference only. It cannot establish iPhone/iPad network reachability or reproduce URLSession behavior. Only JSON metadata is requested; no package contents are downloaded.')
    direct = probe('github-direct', GITHUB, True, False)
    mirrored = probe('gh-proxy-mirror', MIRROR, True, True)
    base = urllib.parse.urlsplit(os.environ.get('NMTS_CLOUD_BASE_URL', ''))
    if (base.scheme == 'https' and base.hostname and not base.username and not base.password
            and not base.query and not base.fragment and base.port in (None, 443)):
        cloud = urllib.parse.urlunsplit((base.scheme, base.netloc, base.path.rstrip('/') + '/latest', '', ''))
        probe('cloud-reference-only', cloud, False, False)
    else:
        emit({'source': 'cloud-reference-only', 'error': 'No valid public cloud base configured'})
    summary('The cloud endpoint is only a reference; 1.0.3 ordinary update discovery does not use it. No production service or app configuration is changed by this diagnostic.')
    if direct or mirrored:
        emit({'result': 'At least one ordinary update source returned the expected published IPA metadata'})
        return 0
    emit({'result': 'Neither ordinary update source returned the expected published IPA metadata'})
    return 1


if __name__ == '__main__':
    sys.exit(main())
