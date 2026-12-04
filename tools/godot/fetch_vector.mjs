import {VectorTile} from '@mapbox/vector-tile';
import {PbfReader} from 'pbf';
import {writeFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
const [south,west,north,east]=process.argv.slice(2,6).map(Number);
const out=process.argv[6];
if(![south,west,north,east].every(Number.isFinite)||!out)throw new Error('Expected bbox and output');
const headers={'User-Agent':'Meridiano-Game/1.0'};
const get=async url=>{const response=await fetch(url,{headers,signal:AbortSignal.timeout(20000)});if(!response.ok)throw new Error(response.status+' '+url);return response;};
const tilejson=await (await get('https://tiles.openfreemap.org/planet')).json();
const template=tilejson.tiles?.find(x=>x.startsWith('https://'));if(!template)throw new Error('No HTTPS vector tile source');
const z=14,n=2**z;
const tx=lon=>Math.floor((lon+180)/360*n),ty=lat=>Math.floor((1-Math.asinh(Math.tan(lat*Math.PI/180))/Math.PI)/2*n);
const keys=[];for(let y=ty(north);y<=ty(south);y++)for(let x=tx(west);x<=tx(east);x++)keys.push([x,y]);
const elements=[],seen=new Set();let cursor=0,loaded=0;
const classes={minor:'residential',service:'service',track:'track',path:'path',street:'residential',motorway:'motorway',trunk:'trunk',primary:'primary',secondary:'secondary',tertiary:'tertiary',residential:'residential'};
const add=(layer,feature,x,y)=>{
 const geo=feature.toGeoJSON(x,y,z),p=geo.properties||{};
 const type=geo.geometry.type;
 const pieces=type==='MultiPolygon'?geo.geometry.coordinates.map(c=>c[0]):type==='Polygon'?[geo.geometry.coordinates[0]]:type==='MultiLineString'?geo.geometry.coordinates:type==='LineString'?[geo.geometry.coordinates]:[];
 for(const coordinates of pieces){
  if(coordinates.length<2)continue;
  const key=layer+':'+(feature.id??'')+':'+coordinates.slice(0,2).map(p=>p.map(x=>x.toFixed(6)).join(',')).join(';');if(seen.has(key))continue;seen.add(key);
  let tags;
  if(layer==='building'){
   tags={building:'yes',source:'OpenFreeMap / OpenStreetMap'};
   if(Number(p.render_height)>0)tags.height=String(p.render_height);
   if(Number(p.render_min_height)>0)tags['building:min_level']=String(Number(p.render_min_height)/3);
  }else if(p.class==='aerialway'||p.class==='rail')continue;
  else tags={highway:classes[p.class]||p.subclass||'residential',surface:p.surface,bridge:p.brunnel==='bridge'?'yes':undefined,tunnel:p.brunnel==='tunnel'?'yes':undefined};
  elements.push({type:'way',id:4_000_000_000_000+parseInt(createHash('sha1').update(key).digest('hex').slice(0,12),16),tags,geometry:coordinates.map(([lon,lat])=>({lon,lat}))});
 }
};
await Promise.all(Array.from({length:6},async()=>{while(cursor<keys.length){const [x,y]=keys[cursor++];const url=template.replace('{z}',z).replace('{x}',x).replace('{y}',y);const bytes=new Uint8Array(await (await get(url)).arrayBuffer());const tile=new VectorTile(new PbfReader(bytes));for(const name of ['building','transportation']){const layer=tile.layers[name];if(layer)for(let i=0;i<layer.length;i++)add(name,layer.feature(i),x,y);}loaded++;}}));
if(loaded!==keys.length)throw new Error('Incomplete vector coverage');
await writeFile(out,JSON.stringify({elements,source:'OpenFreeMap / OpenStreetMap (ODbL)',complete:true,tiles:loaded}));
console.log('VECTOR',loaded,'tiles',elements.length,'features');

