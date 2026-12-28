import { mountDashboard } from './dashboard.js';

const statsURL = 'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/stats';
const expired = '登录已失效，请重新登录。';
const el = id => document.getElementById(id);

export async function readSession(auth) {
  const { data, error } = await auth.getSession();
  if (error) throw error;
  const s = data?.session;
  if (!s?.user?.id || s.user.is_anonymous !== false ||
      typeof s.access_token !== 'string' || !s.access_token.trim()) return null;
  return s;
}

function loginError(error) {
  const message = String(error?.message || '');
  if (/limit|frequent|too many|频繁/i.test(message)) return '登录请求过于频繁，请稍后重试。';
  if (/network|fetch|timeout|网络|超时/i.test(message)) return '无法连接登录服务，请检查网络后重试。';
  // Do not disclose whether a given username exists.
  return '登录失败，请检查用户名和密码后重试。';
}

export function start(auth) {
  const login = el('login'), form = el('signIn'), dashboard = el('dashboard');
  const submit = el('submit'), username = el('username'), password = el('password');
  const reveal = el('reveal'), message = el('message'), retry = el('retry');
  let active = null;
  let revision = 0;
  let busy = false;
  let blocked = false;

  function showMessage(text, error = false) {
    message.textContent = text;
    message.classList.toggle('error-text', error);
  }

  function mask(visible) {
    password.type = visible ? 'text' : 'password';
    reveal.setAttribute('aria-pressed', String(visible));
    reveal.title = visible ? '隐藏密码' : '显示密码';
    reveal.setAttribute('aria-label', reveal.title);
  }

  function lock(text = '') {
    revision++;
    active?.controller.abort();
    active = null;
    dashboard.replaceChildren();
    dashboard.hidden = true;
    login.hidden = false;
    form.hidden = false;
    retry.hidden = true;
    mask(false);
    password.value = '';
    showMessage(text, Boolean(text));
  }

  async function logout(reason = '') {
    if (busy) return;
    busy = true;
    blocked = true;
    lock();
    form.hidden = true;
    showMessage('正在退出…');
    try {
      const { error } = await auth.signOut();
      if (error) throw error;
      form.reset();
      lock(reason);
      username.focus();
      blocked = false;
    } catch {
      showMessage('无法确认退出，请检查网络后重试。', true);
      retry.textContent = '重试退出';
      retry.onclick = () => logout(reason);
      retry.hidden = false;
    } finally {
      busy = false;
    }
  }

  async function request(view, sources = false, body) {
    const { signal } = view.controller;
    let session;
    try {
      session = await readSession(auth);
    } catch {
      if (!signal.aborted) lock(expired);
      throw new Error(expired);
    }
    signal.throwIfAborted();
    if (!session || session.user.id !== view.id) {
      lock(expired);
      throw new Error(expired);
    }
    const url = sources ? new URL('/v1/admin/sources', statsURL) : statsURL;
    const response = await fetch(url, {
      method: body ? 'POST' : 'GET',
      body: body ? JSON.stringify(body) : undefined,
      headers: { Authorization: 'Bearer ' + session.access_token, ...(body ? {'Content-Type':'application/json'} : {}) },
      cache: 'no-store', credentials: 'omit', redirect: 'error', signal
    });
    signal.throwIfAborted();
    if (sources && response.status === 403) throw new Error('当前账号无音源管理权限');
    if (sources && !response.ok && response.status !== 401) {
      const data = await response.json().catch(() => ({}));
      throw new Error(data.error || '音源服务暂不可用');
    }
    if ([401, 403].includes(response.status)) {
      await logout(expired);
      throw new Error(expired);
    }
    if (!response.ok) throw new Error('统计服务暂不可用（HTTP ' + response.status + '）');
    return response.json();
  }

  function open(session) {
    if (active?.id === session.user.id) return;
    lock();
    const view = { id: session.user.id, controller: new AbortController() };
    active = view;
    form.reset();
    dashboard.append(el('view').content.cloneNode(true));
    const { signal } = view.controller;
    el('signOut').addEventListener('click', () => logout(), { signal });
    mountDashboard({ signal, fetchStats: () => request(view), fetchSources: body => request(view, true, body) });
    login.hidden = true;
    dashboard.hidden = false;
  }

  async function sync() {
    if (blocked || busy) return;
    const rev = ++revision;
    try {
      const session = await readSession(auth);
      if (revision !== rev) return;
      if (session) open(session);
      else if (active || form.hidden) lock(active ? expired : '');
    } catch {
      if (revision === rev) lock('无法检查登录状态，请重新登录。');
    }
  }

  reveal.addEventListener('click', () => mask(password.type === 'password'));
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (busy || blocked) return;
    if (!username.value.trim()) {
      username.focus();
      showMessage('请输入用户名。', true);
      return;
    }
    const rev = ++revision;
    busy = submit.disabled = true;
    submit.textContent = '正在登录…';
    showMessage('');
    try {
      const { error } = await auth.signInWithPassword({
        username: username.value.trim(), password: password.value
      });
      if (error) throw error;
      const session = await readSession(auth);
      if (rev !== revision) return;
      if (!session) return lock('无法确认登录状态，请重试。');
      open(session);
    } catch (error) {
      if (rev !== revision) return;
      lock(loginError(error));
      password.focus();
    } finally {
      busy = submit.disabled = false;
      submit.textContent = '登录';
    }
  });

  auth.onAuthStateChange(event => {
    if (event === 'SIGNED_OUT') {
      if (!blocked && (active || busy)) lock(active ? expired : '');
    } else {
      // Leave the SDK callback before asking it to read the latest session.
      setTimeout(sync, 0);
    }
  });
  window.addEventListener('pagehide', () => {
    lock();
    form.hidden = true;
  });
  window.addEventListener('pageshow', event => { if (event.persisted) sync(); });
  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) sync();
  });
  sync();
}
