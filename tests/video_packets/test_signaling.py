"""Exercise the real portal signaling functions and C peer-lifetime guard."""
import ast
from pathlib import Path
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[2]
class SignalingTest(unittest.TestCase):
    def test_portal_candidates_stop_and_offer_cancellation(self):
        lines=(ROOT/'firmware/module_portal/jr_portal_v16.h').read_text().splitlines()
        prefixes=('let rtcPc=','function setupVideoDc(','function rtcCandidateKey(','async function rtcSendLocalCandidate(',
                  'async function rtcHandleSignal(','async function startWebRtc(','async function stopWebRtc(')
        actual=''.join(ast.literal_eval(line.rstrip(";")) for line in lines if line.startswith('"') and ast.literal_eval(line.rstrip(";")).startswith(prefixes))
        harness=r'''
const assert=require('node:assert/strict');
const posts=[],logs=[];const udp='candidate:1 1 udp 1 192.168.1.2 5000 typ host';
const tcp='candidate:2 1 tcp 1 192.168.1.2 9 typ host tcptype active';
let trackStops=0,dcCreates=0,unblock=null,pauseOffer=false,resetCalls=0;
const stream={getTracks(){return [{stop(){trackStops++;}}];},getAudioTracks(){return [];}};
const navigator={mediaDevices:{async getUserMedia(){return stream;}}};
class RTCPeerConnection {
 constructor(){this.connectionState='new';}
 async setRemoteDescription(d){if(pauseOffer)await new Promise(r=>unblock=r);this.remoteDescription=d;}
 createDataChannel(){dcCreates++;return {close(){if(this.onclose)this.onclose();}};}
 async createAnswer(){return {type:'answer',sdp:'a='+udp+'\r\n'};}
 async setLocalDescription(d){this.localDescription=d;}
 close(){this.connectionState='closed';}
}
class EventSource{static CLOSED=2;close(){this.readyState=2;}}
function q(){return {};}
async function handleVideoDcMessage(){}
function resetJpegReasm(){resetCalls++;}
function liveLogAdd(s){logs.push(s);}
function updateRtcControls(){}
function updateMemoryFromHeartbeat(){}
function setState(){}
function feedback(){}
async function rtcPost(o){posts.push(o);}
async function rtcAddRemoteCandidate(){}
(async()=>{
 await startWebRtc();const pc=rtcPc,session=rtcSession;
 // One UDP candidate already present in SDP must not be posted twice.
 rtcPendingLocal.push(udp,tcp);
 await rtcHandleSignal({type:'offer',sdp:'offer'},session);
 assert.equal(posts.filter(x=>x.type==='answer').length,1);
 assert.equal(posts.filter(x=>x.type==='candidate').length,0);
 const extra='candidate:3 1 udp 2 192.168.1.3 5001 typ host';
 await rtcSendLocalCandidate(extra,pc,session);
 await rtcSendLocalCandidate(extra+' generation 0',pc,session);
 assert.equal(posts.filter(x=>x.type==='candidate').length,1);
 // Signal work arriving after stop cannot access the old peer.
 const oldDc=rtcVideoDc;await stopWebRtc();const count=posts.length;
 await rtcSendLocalCandidate(extra,pc,session);
 await rtcHandleSignal({type:'offer',sdp:'stale'},session);
 assert.equal(posts.length,count);assert.equal(rtcPc,null);assert.equal(trackStops,1);
 // Stop while setRemoteDescription is pending must not create a data channel/answer.
 await startWebRtc();pauseOffer=true;const beforeDc=dcCreates;
 const pending=rtcHandleSignal({type:'offer',sdp:'offer'},rtcSession);
 await Promise.resolve();assert(unblock);
 await stopWebRtc();const beforePosts=posts.length;unblock();await pending;
 assert.equal(dcCreates,beforeDc);assert.equal(posts.length,beforePosts);
 // EventSource offer and ICE messages are handled in sequence.
 pauseOffer=false;await startWebRtc();pauseOffer=true;
 rtcEs.onmessage({data:JSON.stringify({type:'offer',sdp:'offer'})});
 rtcEs.onmessage({data:JSON.stringify({type:'candidate',candidate:extra})});
 await Promise.resolve();unblock();await rtcSignalChain;
 const resetBefore=resetCalls;oldDc.onclose();assert.equal(resetCalls,resetBefore);
 assert.equal(rtcAnswerSent,true);assert.equal(logs.filter(s=>s.startsWith('SIGNAL_ERROR')).length,0);
 await stopWebRtc();console.log('Portal signaling: UDP dedupe, stale work, canceled offer and serialized messages passed');
})().catch(e=>{console.error(e);process.exitCode=1;});
'''
        r=subprocess.run(['node','-e',actual+harness],capture_output=True,text=True,timeout=20)
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertIn('serialized messages passed',r.stdout)

    def test_c_signaling_cannot_send_to_closed_peer(self):
        source=(ROOT/'firmware/module_audio/jr_webrtc_audio.c').read_text()
        start=source.index('static int send_remote_signal(')
        end=source.index('static int send_sse(',start)
        shim=r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#define ESP_LOGI(...) ((void)0)
#define pdMS_TO_TICKS(ms) (ms)
#define pdTRUE 1
#define ESP_PEER_ERR_WRONG_STATE -3
#define ESP_PEER_ERR_INVALID_ARG -1
#define ESP_PEER_MSG_TYPE_SDP 1
#define ESP_PEER_MSG_TYPE_CANDIDATE 2
typedef struct {int type;uint8_t *data;int size;} esp_peer_msg_t;
static void *peer=(void*)1,*session_mutex=(void*)2;
static bool session_running=true,locked;static int sends,result;
static int xSemaphoreTake(void *m,unsigned ms){assert(m==session_mutex && ms==1000 && !locked);locked=true;return pdTRUE;}
static void xSemaphoreGive(void *m){assert(m==session_mutex && locked);locked=false;}
static int esp_peer_send_msg(void *p,esp_peer_msg_t *msg){assert(locked && p==peer && msg->size>0);sends++;return result;}
'''
        main=r'''
int main(void){
 assert(send_remote_sdp("sdp")==0 && sends==1 && !locked);
 assert(send_remote_candidate("candidate")==0 && sends==2 && !locked);
 result=-2;assert(send_remote_candidate("candidate")==-2 && sends==3);
 session_running=false;
 assert(send_remote_candidate("late")==ESP_PEER_ERR_WRONG_STATE && sends==3 && !locked);
 peer=0;assert(send_remote_sdp("late")==ESP_PEER_ERR_WRONG_STATE && sends==3);
 assert(send_remote_candidate(0)==ESP_PEER_ERR_INVALID_ARG);
 assert(send_remote_sdp(0)==ESP_PEER_ERR_INVALID_ARG);
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);(p/'test.c').write_text(shim+source[start:end]+main)
            r=subprocess.run(['gcc','-std=c11','-Wall','-Wextra','-Werror','-fsanitize=undefined',str(p/'test.c'),'-o',str(p/'test')],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stderr)
            r=subprocess.run([str(p/'test')],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stderr)
