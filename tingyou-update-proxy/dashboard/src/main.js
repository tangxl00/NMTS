import cloudbase from '@cloudbase/js-sdk';
import { start } from './login.js';

async function main() {
  const response = await fetch('/dashboard-public.json', {cache:'no-store', redirect:'error'});
  if (!response.ok) throw Error('Missing browser configuration');
  const {publishableKey} = await response.json();
  if (!publishableKey) throw Error('Invalid browser configuration');
  const app = cloudbase.init({
    env: 'tingshu-d2gjera4688800c8e',
    region: 'ap-shanghai',
    accessKey: publishableKey,
    auth: { detectSessionInUrl: false }
  });
  start(app.auth);
}
main().catch(() => {
  document.getElementById('message').textContent = '登录服务初始化失败，请刷新页面重试。';
  const retry = document.getElementById('retry');
  retry.hidden = false;
  retry.onclick = () => location.reload();
});
