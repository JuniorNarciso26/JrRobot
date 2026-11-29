import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
const source=readFileSync(new URL('../panel.js',import.meta.url),'utf8');
const prefixes=source.match(/^const FIRMWARE_PREFIXES=.*$/m)?.[0];
const predicate=source.match(/^function currentFirmware\(\).*$/m)?.[0];
assert(prefixes && predicate);
const context=vm.createContext({});
vm.runInContext('let device=null;\n'+prefixes+'\n'+predicate,context);
function accepted(device){return vm.runInContext('device='+JSON.stringify(device)+';currentFirmware()',context);}
test('panel accepts released V2.2 and the preceding V2.1/unified versions',()=>{
 for(const version of ['JrBot_V2.2','JrBot_V2.1','JrBot_V2.2_VOICE_UNIFIED','JrBot_V1.8.4S','JrBot_V1S_WIFI','JRBotV2_02'])
  assert.equal(accepted({version,hardware:'JRBOT-HW-04'}),true,version);
});
test('panel still rejects unknown firmware and a different board',()=>{
 assert.equal(accepted(null),false);
 assert.equal(accepted({version:'OtherRobot_V2.2',hardware:'JRBOT-HW-04'}),false);
 assert.equal(accepted({version:'JrBot_V2.2',hardware:'OTHER-BOARD'}),false);
 assert.equal(accepted({version:22,hardware:'JRBOT-HW-04'}),false);
});
