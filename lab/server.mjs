// node server.mjs PORT SITEDIR : the site as it is (only Drive's address and the folder ids changed) + a fake Drive
import http from 'http';import fs from 'fs';import path from 'path';
const PORT=+process.argv[2];let SITE=process.argv[3];const M='macos/ci/media/';const F='application/vnd.google-apps.folder';
let MODE=process.env.DRIVE||'none';/* none: no small copies; public: small copies open; private: folder shared with nobody */
const T={},rd=f=>fs.readFileSync(M+f);const add=(id,o)=>{T[id]=Object.assign({createdTime:'2026-11-01T00:00:00.000Z',modifiedTime:'2026-11-01T00:00:00.000Z'},o);};
function flacTags(b,tags){let p=4,bl=[];for(;;){const h=b[p],n=b.readUIntBE(p+1,3);bl.push([h&127,b.subarray(p+4,p+4+n)]);p+=4+n;if(h&128)break;}
 const v=Buffer.from('ref'),es=Object.entries(tags).map(([k,x])=>Buffer.from(k+'='+x));const le=n=>{const x=Buffer.alloc(4);x.writeUInt32LE(n);return x;};
 const c=Buffer.concat([le(v.length),v,le(es.length),...es.flatMap(e=>[le(e.length),e])]);bl=bl.filter(x=>x[0]===0||x[0]===3);bl.push([4,c],[1,Buffer.alloc(2000)]);
 return Buffer.concat([Buffer.from('fLaC'),...bl.flatMap(([t,x],i)=>{const h=Buffer.alloc(4);h[0]=t|(i===bl.length-1?128:0);h.writeUIntBE(x.length,1,3);return[h,x];}),b.subarray(p)]);}
const a1=rd('a1.flac'),a3=rd('a3.flac');const LRC='[00:00.50]Dòng một\n[00:02.00]Dòng hai\n[00:04.00]Dòng ba';
const libs={LIBJPFLAC000:'MUSIC (FLAC)',LIBJPOPUS000:'MUSIC (OPUS)',LIBUSFLAC000:'USUK (FLAC)',LIBUSOPUS000:'USUK (OPUS)'};
for(const [l,n] of Object.entries(libs)){add(l,{name:n,mimeType:F,parent:null});const op=/OPUS/.test(l),us=/US/.test(l.slice(3,5));
 for(let a=0;a<(us?6:14);a++){const al='al'+l.slice(3,8)+String(a).padStart(4,'0');const art=(us?'Band ':'Nghệ sĩ ')+(a%7),alb='Album '+(us?'U':'J')+a;
  add(al,{name:art+' - '+alb,mimeType:F,parent:l});if(a%5!==4)add('cv'+al,{name:'cover.jpg',mimeType:'image/jpeg',parent:al,data:process.env.BIG&&!(a%2)?fs.readFileSync('lab/big.jpg'):rd(a%2?'cb.jpg':'ca.jpg')});
  for(let s=0;s<4;s++){const title=(us?'Song ':'Bài hát ')+a+'.'+s;const id='sg'+al.slice(2)+s;
   add(id,{name:String(s+1).padStart(2,'0')+' '+title+(op?'.opus':'.flac'),mimeType:op?'audio/ogg':'audio/flac',parent:al,
    data:op?rd('b1.opus'):flacTags(s%2?a3:a1,{TITLE:title,ARTIST:s===3?art+' feat. Khách':art,ALBUMARTIST:art,ALBUM:alb,DATE:'20'+(10+a),...(s===0?{LYRICS:LRC}:{}),...(s===1&&a===1?{RATING:'5'}:{})})});}}}
const log=[];http.createServer((q,r)=>{const u=new URL(q.url,'http://x');const send=(c,b,t,x={})=>{r.writeHead(c,{'Content-Type':t,'Content-Length':b.length,'Cache-Control':'no-cache',...x});q.method==='HEAD'?r.end():r.end(b);};
 const J=(o,c=200)=>send(c,Buffer.from(JSON.stringify(o)),'application/json');
 if(u.pathname==='/__site'){SITE=u.searchParams.get('d');return J({SITE});} if(u.pathname==='/__mode'){MODE=u.searchParams.get('m');return J({MODE});} if(u.pathname.startsWith('/thumb/')){log.push('THUMB '+u.pathname);const v=T[u.pathname.slice(7).split('=')[0]];return MODE==='public'&&v?send(200,v.data,v.mimeType):send(403,Buffer.from('login'),'text/plain');} if(u.pathname==='/__log'){const l=log.splice(0);return J(l);}
 const meta=(id)=>{const v=T[id];return {id,name:v.name,mimeType:v.mimeType,size:v.data?String(v.data.length):undefined,thumbnailLink:MODE!=='none'&&v.mimeType==='image/jpeg'?'http://localhost:'+PORT+'/thumb/'+id+'=s220':undefined,createdTime:v.createdTime,modifiedTime:v.modifiedTime,capabilities:{canEdit:true}};};
 if(u.pathname.startsWith('/upload/')||u.pathname.startsWith('/drive/v3/')){log.push(q.method+' '+u.pathname+' '+(q.headers.range||'')+(q.headers.authorization?' auth':''));
  if(MODE==='private'&&q.headers.authorization!=='Bearer T')return J({error:{code:404,errors:[{reason:'notFound'}]}},404);
  const rest=u.pathname.replace(/^\/upload/,'').slice(10);
  if(q.method==='PATCH'){const id=rest.slice(6),ch=[];q.on('data',c=>ch.push(c));q.on('end',()=>{T[id].data=Buffer.concat(ch);T[id].modifiedTime=new Date().toISOString();J(meta(id));});return;}
  if(rest==='about')return J({user:{displayName:'Test',emailAddress:'t@example.com'}});
  if(rest==='files'){const m=/'([^']+)' in parents/.exec(u.searchParams.get('q')||'');return J({files:Object.keys(T).filter(k=>T[k].parent===(m&&m[1])).map(meta)});}
  const id=rest.slice(6),v=T[id];if(!v)return J({error:{code:404,errors:[{reason:'notFound'}]}},404);if(u.searchParams.get('alt')!=='media')return J(meta(id));
  const m=/bytes=(\d+)-(\d*)/.exec(q.headers.range||'');if(m){const a=+m[1],b=Math.min(m[2]?+m[2]:1e12,v.data.length-1);if(a>b)return send(416,Buffer.alloc(0),'text/plain');return send(206,v.data.subarray(a,b+1),v.mimeType,{'Content-Range':`bytes ${a}-${b}/${v.data.length}`,'Accept-Ranges':'bytes'});}
  return send(200,v.data,v.mimeType,{'Accept-Ranges':'bytes'});}
 const n=u.pathname.slice(1)||'index.html';if(n.includes('/')||!fs.existsSync(path.join(SITE,n)))return send(404,Buffer.from('no'),'text/plain');
 let b=fs.readFileSync(path.join(SITE,n));const e=n.split('.').pop();
 if(n==='index.html'||n==='sw.js'){let s=b.toString();const B='http://localhost:'+PORT;s=s.replaceAll('https://www.googleapis.com/drive/v3/files',B+'/drive/v3/files').replaceAll('https://www.googleapis.com/upload/',B+'/upload/');
  s=s.replaceAll('1F9qxmhqOJ2t0LB0zU37pTcRWF96P8JwL','LIBJPFLAC000').replaceAll('1MoGBc5I72nZx8k01zZSiL0OV73OX1NvY','LIBJPOPUS000').replaceAll('1sqHjE4kz6FfBQxkegZ6OCik32z3PniQG','LIBUSFLAC000').replaceAll('1jv9pRUnhbuCxSHHioR0v7eWPoydlDdfP','LIBUSOPUS000');
  s=s.replaceAll('/^https:\\/\\/[a-z0-9.-]+\\.googleusercontent\\.com\\//','/^http:\\/\\/localhost:'+PORT+'\\/thumb\\//');
  if(n==='index.html')s=s.replace(/<link[^>]*fonts\.googleapis[^>]*>/g,'');b=Buffer.from(s);}
 send(200,b,{html:'text/html; charset=utf-8',js:'text/javascript',png:'image/png',webmanifest:'application/manifest+json'}[e]||'application/octet-stream');
}).listen(PORT,'127.0.0.1',()=>console.log('up',PORT,SITE,Object.keys(T).length));
