import WebSocket from 'ws';import {randomUUID as u} from 'crypto';
const open=(id)=>new Promise(r=>{const w=new WebSocket(`wss://0.peerjs.com/peerjs?key=peerjs&id=${id}&token=${u()}&version=1.5.4`);w.id=id;w.got=[];w.on('message',m=>{const o=JSON.parse(m);if(o.type=='OPEN')r(w);else w.got.push(o.type)});w.on('close',(c,x)=>{w.closed=`${c} ${x}`});w.on('error',e=>{w.err=e.message;r(w)})});
const wait=t=>new Promise(r=>setTimeout(r,t));
const sdp=n=>'v=0\r\n'+'a=x\r\n'.repeat(Math.ceil(n/5));
const tests={
 custom_small:d=>[{type:'OFFER',dst:d,payload:{attempt:u(),sdp:'v=0'}}],
 custom_5k:d=>[{type:'OFFER',dst:d,payload:{attempt:u(),sdp:sdp(4800)}}],
 peerjs_small:d=>[{type:'OFFER',dst:d,payload:{sdp:{type:'offer',sdp:'v=0'},type:'data',connectionId:'dc_'+u(),label:'x',reliable:true,serialization:'binary'}}],
 peerjs_5k:d=>[{type:'OFFER',dst:d,payload:{sdp:{type:'offer',sdp:sdp(4800)},type:'media',connectionId:'mc_'+u()}}],
 peerjs_9k:d=>[{type:'OFFER',dst:d,payload:{sdp:{type:'offer',sdp:sdp(9000)},type:'media',connectionId:'mc_'+u()}}],
 cand_custom:d=>[{type:'CANDIDATE',dst:d,payload:{attempt:u(),candidate:{sdp:'candidate:1 1 udp 1 1.1.1.1 1 typ host',line:0,mid:'0'}}}],
 cand_peerjs:d=>[{type:'CANDIDATE',dst:d,payload:{candidate:{candidate:'candidate:1 1 udp 1 1.1.1.1 1 typ host',sdpMLineIndex:0,sdpMid:'0'},type:'data',connectionId:'dc_'+u()}}],
 cand_x9:d=>Array.from({length:9},()=>({type:'CANDIDATE',dst:d,payload:{candidate:{candidate:'candidate:1 1 udp 1 1.1.1.1 1 typ host',sdpMLineIndex:0,sdpMid:'0'},type:'data',connectionId:'dc_a'}})),
 heartbeat:d=>[{type:'HEARTBEAT'}],
};
for(const [n,f] of Object.entries(tests)){const a=await open('probe-baby-'+u().slice(0,8)),b=await open(u());for(const m of f(a.id))b.send(JSON.stringify(m));await wait(2500);console.log('PROBE',n,'| receiver got',a.got.join(',')||'nothing','| sender closed:',b.closed||'no',b.err||'','| receiver closed:',a.closed||'no');a.close();b.close();await wait(700)}
const c=await open('home-baby-monitor-app-parent-'+u().toUpperCase()),d=await open('home-baby-monitor-app-ABCDEFGHJK');c.send(JSON.stringify(tests.peerjs_small(d.id)[0]));await wait(2500);console.log('PROBE long ids | got',d.got.join()||'nothing','| closed:',c.closed||'no');process.exit()
