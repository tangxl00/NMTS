"""Publish visual previews from a GitHub runner to a dedicated design branch."""
import base64
import json
import os
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen
if os.environ.get('RUNNER_ENVIRONMENT')!='github-hosted': raise SystemExit('GitHub hosted runner required')
repo='tangxl00/NMTS'
assert os.environ['GITHUB_REPOSITORY']==repo
branch='nmts-splash-preview'

def api(path,body=None,method=None):
    headers={'Authorization':'Bearer '+os.environ['GH_TOKEN'],'Accept':'application/vnd.github+json'}
    data=None if body is None else json.dumps(body).encode()
    with urlopen(Request('https://api.github.com/repos/'+repo+'/'+path,data=data,headers=headers,method=method),timeout=60) as response:
        return json.load(response)

try: head=api('git/ref/heads/'+branch)['object']['sha']
except HTTPError as error:
    if error.code!=404: raise
    head=os.environ['GITHUB_SHA']; api('git/refs',{'ref':'refs/heads/'+branch,'sha':head})
tree=[]; root=Path(os.environ['RUNNER_TEMP'])/'nmts-visuals'
files=list(root.glob('splash-*.gif'))+list(root.glob('splash-*-still.png'))
assert len(files)==10
for file in files:
    blob=api('git/blobs',{'content':base64.b64encode(file.read_bytes()).decode(),'encoding':'base64'})
    tree.append({'path':'docs/splash/'+file.name,'mode':'100644','type':'blob','sha':blob['sha']})
readme='# 牛马听书 · 四版开屏动效\n\n设计源码：'+os.environ['GITHUB_SHA']+'。静音循环预览，尚未替换正式客户端。\n\n![四案对比](splash-four.gif)\n\n'
for key,name,description in [('a','奶油翻书','纸页展开，角色轻盈弹入'),('b','薄荷声波','耳机落下，声波扩散'),('c','下班车窗','城市后退，故事开始'),('d','月下故事','星光汇聚，角色安静漂浮')]:
    readme+='## '+key.upper()+' · '+name+'\n\n'+description+'。\n\n![动效](splash-'+key+'.gif)\n\n'
blob=api('git/blobs',{'content':readme,'encoding':'utf-8'})
tree.append({'path':'docs/splash/README.md','mode':'100644','type':'blob','sha':blob['sha']})
base=api('git/commits/'+head); created=api('git/trees',{'base_tree':base['tree']['sha'],'tree':tree})
commit=api('git/commits',{'message':'design: render four silent NMTS launch concepts','tree':created['sha'],'parents':[head]})
api('git/refs/heads/'+branch,{'sha':commit['sha']},method='PATCH')
url='https://raw.githubusercontent.com/'+repo+'/'+commit['sha']+'/docs/splash/splash-four.gif'
print('PREVIEW_COMMIT='+commit['sha']); print('PREVIEW_URL='+url)
with open(os.environ['GITHUB_STEP_SUMMARY'],'a') as summary:
    summary.write('# 牛马听书四版开屏动效\n\nSource: '+os.environ['GITHUB_SHA']+'\n\n![四版对比]('+url+')\n\n')
    summary.write('Silent, rendered and verified on a GitHub hosted runner. No local artifact download.\n')
