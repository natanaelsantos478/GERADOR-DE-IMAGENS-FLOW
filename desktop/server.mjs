import http from 'node:http';
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { promises as fs, createReadStream } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const cache = process.env.MERIDIANO_CACHE || path.join(process.env.APPDATA || os.tmpdir(), 'Godot', 'app_userdata', 'Meridiano Batalha');
const sessions = path.join(cache, 'sessions');
const token = randomBytes(24).toString('hex');
const allowedOrigins = new Set(['http://127.0.0.1:5173', 'http://localhost:5173', 'http://127.0.0.1:4173', 'http://localhost:4173']);
const port = Number(process.env.MERIDIANO_BRIDGE_PORT || 8766);
let active = null;
const history = new Map();
const json = (res, code, data) => { res.writeHead(code, {'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'}); res.end(JSON.stringify(data)); };
const exists = async p => { try { await fs.access(p); return true; } catch { return false; } };
const writeJson = (p, data) => fs.writeFile(p, JSON.stringify(data, null, 2), 'utf8');
async function readBody(req) {
  let data = ''; for await (const chunk of req) { data += chunk; if (data.length > 8_000_000) throw new Error('Pacote muito grande'); }
  return JSON.parse(data || '{}');
}
function validate(input) {
  if (!input || input.version !== 1 || !input.battle || !Array.isArray(input.battle.sides) || input.battle.sides.length !== 2) throw new Error('Pacote de batalha inválido');
  if (![input.lon, input.lat].every(Number.isFinite) || Math.abs(input.lon) > 180 || Math.abs(input.lat) > 85) throw new Error('Coordenadas inválidas');
  let count = 0;
  for (const side of input.battle.sides) {
    if (!Array.isArray(side.squads) || side.squads.length > 300) throw new Error('Forças inválidas');
    for (const unit of side.squads) {
      if (!/^[\w-]+:\d+$/.test(unit.ref) || !Number.isInteger(unit.count) || unit.count < 1 || unit.count > 5000) throw new Error('Unidade inválida');
      count += unit.count;
    }
  }
  // Big forces are fine: the game only puts what the machine can run on the field (budget) and keeps the rest as a reserve.
  if (count > 20000) throw new Error('A batalha excede o limite de 20000 grupos/veículos');
  if (input.battle.budget !== undefined && !(Number.isInteger(input.battle.budget) && input.battle.budget >= 150 && input.battle.budget <= 3000)) throw new Error('Orçamento inválido');
  // marks of earlier battles: plain number lists, bounded
  if (input.scars !== undefined) {
    for (const k of ['craters', 'ruins', 'burned']) {
      const list = input.scars?.[k];
      if (list !== undefined && (!Array.isArray(list) || list.length > 20000 || !list.every((m) => Array.isArray(m) && m.length <= 4 && m.every(Number.isFinite)))) throw new Error('Marcas inválidas');
    }
  }
  // structures of the area: the model name becomes a file name in the pack, so only plain names pass
  if (input.sites !== undefined) {
    if (!Array.isArray(input.sites) || input.sites.length > 200) throw new Error('Estruturas inválidas');
    for (const st of input.sites) {
      if (!st || typeof st.ref !== 'string' || !/^[a-z_]+$/.test(String(st.model)) || ![st.lon, st.lat, st.sizeM, st.health].every(Number.isFinite)) throw new Error('Estrutura inválida');
    }
  }
  return input;
}
function publicState(s) {
  return {id:s.id, state:s.state, stage:s.stage, progress:s.progress, error:s.error || null, result:s.result || null, battleId:s.input.battle.strategicBattleId};
}
async function persist(s) { await writeJson(path.join(s.dir,'session.json'), {...publicState(s), input:s.input}); }
function run(file, args, options = {}) {
  return spawn(file, args, {cwd:root, windowsHide:true, shell:false, env:{...process.env, PYTHONUNBUFFERED:'1', MERIDIANO_CACHE:cache, MERIDIANO_ENABLE_REGION_AI:'0', MERIDIANO_NODE:process.execPath}, ...options});
}
async function prepare(input) {
  if (active && ['building','running'].includes(active.state)) throw new Error('Já existe uma batalha em preparação ou aberta');
  const id = randomBytes(12).toString('hex'), dir=path.join(sessions,id);
  await fs.mkdir(dir,{recursive:true});
  const s={id,dir,input,state:'building',stage:'Preparando dados da batalha',progress:0,child:null};
  active=s; history.set(id,s);
  await writeJson(path.join(dir,'input.json'),input); await persist(s);
  const bundledPython=path.join(root,'runtime','python','python.exe');
  const python = process.env.MERIDIANO_PYTHON || (await exists(bundledPython) ? bundledPython : 'python');
  const child=run(python, [path.join(root,'tools','godot','build_pack.py'), path.join(dir,'input.json'), id]); s.child=child;
  let log='';
  child.stdout.on('data', b => {
    const value=b.toString(); log=(log+value).slice(-12000);
    for (const line of value.split(/\r?\n/)) if (line.startsWith('PROGRESS ')) {
      const split=line.indexOf(' ',9); s.progress=Number(line.slice(9,split)); s.stage=line.slice(split+1);
    }
    void persist(s);
  });
  child.stderr.on('data', b=>{ log=(log+b.toString()).slice(-12000); });
  child.on('error', e=>{s.error=e.message; s.state='error'; void persist(s);});
  child.on('close', async code=>{
    if (s.state==='cancelled') return;
    if (code!==0) {s.state='error';s.error=log.slice(-3500)||'Falha ao gerar o cenário'; await persist(s);return;}
    const pack=path.join(cache,'packs',id);
    if (!await exists(path.join(pack,'battle.json'))) {s.state='error';s.error='Gerador não produziu battle.json';await persist(s);return;}
    s.state='ready';s.stage='Cenário pronto';s.progress=1; s.child=null; await persist(s);
  });
  return s;
}
async function launch(s) {
  if (s.state!=='ready') throw new Error('O cenário ainda não está pronto');
  const bundled=path.join(root,'runtime','Godot.exe');
  const godot=process.env.MERIDIANO_GODOT || (await exists(bundled) ? bundled : path.join(process.env.LOCALAPPDATA,'Programs','Godot','Godot_v4.7.2-stable_win64.exe'));
  const pack=path.join(cache,'packs',s.id);
  const mainPack=path.join(root,'runtime','Meridiano.pck');
  const gameArgs=await exists(mainPack)?['--path',path.join(root,'runtime'),'--main-pack',mainPack]:['--path',path.join(root,'godot'),'res://scenes/battle.tscn'];
  const host=path.join(root,'Meridiano.exe');
  const embed=await exists(host);
  // Installed app: the battle is laid over the campaign window by the Meridiano helper. Until that happens the Godot
  // window must not be seen as an app of its own (maximised, with a title bar, in the middle of the screen): it is born
  // windowed and far off the screen, and the helper moves it over the campaign window as soon as it exists.
  const place=embed?['--windowed','--resolution','1280x720','--position','-20000,-20000']:[];
  const args=[...gameArgs,...place,'--','--battle',pack,'--keep','--session',s.id,'--result',path.join(s.dir,'result.json')];
  const child=run(godot,args,{cwd:await exists(mainPack)?path.join(root,'runtime'):root}); s.child=child;s.state='running';s.stage='Batalha aberta no Godot'; await persist(s);
  if (child.pid && embed) spawn(host,['--embed',String(child.pid)],{cwd:root,detached:true,stdio:'ignore',windowsHide:true}).unref();
  child.stdout.on('data',()=>{});child.stderr.on('data',b=>{s.runtimeLog=((s.runtimeLog||'')+b.toString()).slice(-12000);});
  child.on('error',e=>{s.state='error';s.error=e.message;void persist(s);});
  child.on('close',async()=>{
    try {
      s.result=JSON.parse(await fs.readFile(path.join(s.dir,'result.json'),'utf8'));
      if (s.result.session!==s.id || s.result.strategicBattleId!==s.input.battle.strategicBattleId) throw new Error('Resultado pertence a outra batalha');
      s.state=s.result.outcome==='interrupted'?'interrupted':'finished';
    } catch(e) {s.state='interrupted';s.error='A batalha fechou sem resultado confirmado. A campanha foi preservada.';}
    s.child=null; await persist(s);
  });
}
const bridge=http.createServer(async(req,res)=>{
  const origin=req.headers.origin;
  if (origin && !allowedOrigins.has(origin)) return json(res,403,{error:'Origem não permitida'});
  if (origin) res.setHeader('Access-Control-Allow-Origin',origin);
  res.setHeader('Access-Control-Allow-Headers','Content-Type,X-Meridiano-Token');
  res.setHeader('Access-Control-Allow-Methods','GET,POST,OPTIONS');
  if (req.method==='OPTIONS') {res.writeHead(204);res.end();return;}
  const u=new URL(req.url,'http://127.0.0.1');
  try {
    if (u.pathname==='/status' && req.method==='GET') return json(res,200,{version:1,token,installation:root,active:active?publicState(active):null});
    if (req.method==='POST' && req.headers['x-meridiano-token']!==token) return json(res,403,{error:'Sessão local inválida'});
    if(u.pathname==='/shutdown' && req.method==='POST') {if(active?.state==='running')throw new Error('Feche a batalha antes de sair');active?.child?.kill();json(res,200,{ok:true});setTimeout(()=>process.exit(0),100);return;}
    if (u.pathname==='/prepare' && req.method==='POST') return json(res,202,publicState(await prepare(validate(await readBody(req)))));
    const m=u.pathname.match(/^\/battle\/([a-f0-9]{24})(?:\/(launch|cancel|ack))?$/);
    if (m) {
      let s=history.get(m[1]);
      if(!s) {
        const dir=path.join(sessions,m[1]); const saved=JSON.parse(await fs.readFile(path.join(dir,'session.json'),'utf8'));
        s={...saved,dir,child:null};
        if(['building','running'].includes(s.state)) {s.state='interrupted';s.error='O aplicativo foi reiniciado durante a batalha.';}
        history.set(s.id,s);
      }
      if(req.method==='GET' && !m[2]) return json(res,200,publicState(s));
      if(req.method==='POST' && m[2]==='launch') {await launch(s);return json(res,200,publicState(s));}
      if(req.method==='POST' && m[2]==='cancel') {
        if(s.state==='running') throw new Error('Use Voltar à campanha dentro da batalha');
        s.state='cancelled';s.child?.kill();s.child=null; await persist(s);
        await fs.rm(path.join(cache,'packs',s.id),{recursive:true,force:true});
        return json(res,200,publicState(s));
      }
      if(req.method==='POST' && m[2]==='ack') {
        if(!['finished','interrupted','cancelled','error'].includes(s.state)) throw new Error('Batalha ainda em andamento');
        s.state='acknowledged';await persist(s);
        await fs.rm(path.join(cache,'packs',s.id),{recursive:true,force:true});
        return json(res,200,publicState(s));
      }
    }
    json(res,404,{error:'Operação não encontrada'});
  } catch(e) {json(res,400,{error:e.message});}
});
bridge.listen(port,'127.0.0.1',()=>console.log('Meridiano bridge http://127.0.0.1:'+port));
if(process.argv.includes('--serve')) {
  const mime={'.html':'text/html','.js':'text/javascript','.css':'text/css','.json':'application/json','.svg':'image/svg+xml','.png':'image/png','.wasm':'application/wasm','.glb':'model/gltf-binary','.ogg':'audio/ogg'};
  const dist=path.join(root,'dist');
  http.createServer(async(req,res)=>{
    try {
      let rel=decodeURIComponent(new URL(req.url,'http://127.0.0.1').pathname);
      if(rel==='/') rel='/index.html';
      const file=path.resolve(dist,'.'+rel);
      if(!file.startsWith(dist+path.sep)) {res.writeHead(403);res.end();return;}
      const stat=await fs.stat(file); if(!stat.isFile()) throw new Error();
      res.writeHead(200,{'Content-Type':mime[path.extname(file)]||'application/octet-stream','Content-Length':stat.size,'Cache-Control':'no-cache'});
      createReadStream(file).pipe(res);
    } catch {res.writeHead(404);res.end('Arquivo não encontrado');}
  }).listen(5173,'127.0.0.1');
}

