import WebSocket from 'ws';import {randomUUID as u} from 'crypto';
const open=(id)=>new Promise(r=>{const w=new WebSocket(`wss://0.peerjs.com/peerjs?key=peerjs&id=${id}&token=${u()}&version=1.5.4`);w.id=id;w.got=[];w.on('message',m=>{const o=JSON.parse(m);if(o.type=='OPEN')r(w);else w.got.push(o.type)});w.on('close',(c,x)=>{w.closed=`${c} ${x}`});w.on('error',e=>{w.err=e.message;r(w)})});
const wait=t=>new Promise(r=>setTimeout(r,t));
const sdp=n=>'v=0\r\n'+'a=x\r\n'.repeat(Math.ceil(n/5));
import wrtc from '@roamhq/wrtc';
const pc=new wrtc.RTCPeerConnection();pc.createDataChannel('x');pc.addTransceiver('audio');pc.addTransceiver('video');const o=await pc.createOffer();await pc.setLocalDescription(o);const R=o.sdp;
const base=()=>({sdp:{type:'offer',sdp:R},type:'media',connectionId:'mc_'+u()});
console.log('PROBE sdp bytes',R.length);
const tests={
 real_custom:d=>[{type:'OFFER',dst:d,payload:{attempt:u(),sdp:R}}],
 real_peerjs:d=>[{type:'OFFER',dst:d,payload:base()}],
 real_peerjs_data:d=>[{type:'OFFER',dst:d,payload:{...base(),type:'data',label:'x',reliable:true,serialization:'json'}}],
 real_answer:d=>[{type:'ANSWER',dst:d,payload:{...base(),sdp:{type:'answer',sdp:R.replace(/actpass/g,'active')}}}],
};
for(const [n,f] of Object.entries(tests)){const a=await open('probe-baby-'+u().slice(0,8)),b=await open(u());for(const m of f(a.id))b.send(JSON.stringify(m));await wait(2500);console.log('PROBE',n,'| receiver got',a.got.join(',')||'nothing','| sender closed:',b.closed||'no',b.err||'','| receiver closed:',a.closed||'no');a.close();b.close();await wait(700)}
process.exit()
