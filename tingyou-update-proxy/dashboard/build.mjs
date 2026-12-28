import { build } from 'esbuild';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';

const { outputFiles } = await build({
  bundle: true, minify: true, platform: 'browser', format: 'iife', target: 'es2022',
  entryPoints: ['src/main.js'], write: false, legalComments: 'inline',
  supported: { 'inline-script': true }
});
const read = file => readFile('src/' + file, 'utf8');
const js = outputFiles[0].text.trim();
if (/<\/script/i.test(js)) throw Error('Unexpected closing script element');
const hash = createHash('sha256').update(js).digest('base64');
const html = (await read('index.html'))
  .replace('%%SCRIPT_HASH%%', hash)
  .replace('<!-- styles -->', '<style>' + await read('dashboard.css') + '\n' + await read('auth.css') + '</style>')
  .replace('<!-- dashboard -->', await read('dashboard.html'))
  .replace('<!-- app -->', () => '<script>' + js + '</script>');
await mkdir('dist', { recursive: true });
await writeFile('dist/index.html', html);
console.log('Built dist/index.html (' + Buffer.byteLength(html) + ' bytes)');
