import cloudbase from '@cloudbase/js-sdk';
import { start } from './login.js';

try {
  const app = cloudbase.init({
    env: 'tingshu-d2gjera4688800c8e',
    region: 'ap-shanghai',
    accessKey: import.meta.env.VITE_PUBLISHABLE_KEY,
    auth: { detectSessionInUrl: false }
  });
  start(app.auth);
} catch {
  document.getElementById('message').textContent = '登录服务初始化失败，请刷新页面重试。';
  const retry = document.getElementById('retry');
  retry.hidden = false;
  retry.onclick = () => location.reload();
}
