// Mestre do jogo: starts a local llama-server with a model already installed by LM Studio. `npm run gm`
// CPU only by default (the game keeps the GPU). Options by environment: GM_MODEL, GM_SERVER, GM_GPU_LAYERS, GM_PORT.
import { spawn } from 'node:child_process';
import { existsSync, readdirSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';

const lm = join(homedir(), '.lmstudio');
const backends = join(lm, 'extensions', 'backends');
const exe = process.platform === 'win32' ? 'llama-server.exe' : 'llama-server';
const list = (d) => (existsSync(d) ? readdirSync(d) : []);
const walk = (d) => list(d).flatMap((n) => (statSync(join(d, n)).isDirectory() ? walk(join(d, n)) : [join(d, n)]));

const server = process.env.GM_SERVER ?? list(backends)
  .filter((n) => existsSync(join(backends, n, exe)))
  .sort((a, b) => a.localeCompare(b, undefined, { numeric: true }))
  .map((n) => join(backends, n, exe))
  .filter((p) => !p.includes('vulkan'))
  .pop();
const model = process.env.GM_MODEL ?? walk(join(lm, 'models'))
  .filter((p) => p.endsWith('.gguf') && /gemma.*it/i.test(p) && !/mmproj/i.test(p))[0];
if (!server || !model) {
  console.error('Não achei o llama-server ou o modelo do LM Studio. Informe GM_SERVER e GM_MODEL.');
  process.exit(1);
}
const vendor = list(join(backends, 'vendor')).filter((n) => /llama-cuda/.test(n)).map((n) => join(backends, 'vendor', n));
const gpu = process.env.GM_GPU_LAYERS ?? '0';
const port = process.env.GM_PORT ?? '8765';
console.log(`Mestre do jogo em http://127.0.0.1:${port}\nModelo: ${model}\nCtrl+C para encerrar.`);
const child = spawn(server, ['-m', model, '-ngl', gpu, '-c', '4096', '-np', '1', '--host', '127.0.0.1', '--port', port, '--jinja', '--log-verbosity', '1'], {
  stdio: 'inherit',
  env: {
    ...process.env,
    PATH: [...vendor, join(server, '..'), process.env.PATH].join(delimiter),
    ...(gpu === '0' ? { CUDA_VISIBLE_DEVICES: '-1' } : {}),
  },
});
child.on('exit', (code) => process.exit(code ?? 0));
