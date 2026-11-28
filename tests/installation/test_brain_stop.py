"""Compile real brain mode transitions: a pending stop must block Live admission."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[2]
class StopTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which('gcc'), 'host compiler required')
    def test_stop_timeout_keeps_mode_until_confirmed_and_can_retry(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)
            (p/'freertos').mkdir()
            (p/'esp_err.h').write_text('#pragma once\ntypedef int esp_err_t;\n#define ESP_OK 0\n#define ESP_FAIL -1\n#define ESP_ERR_TIMEOUT 2\n#define ESP_ERR_INVALID_STATE 3\nconst char *esp_err_to_name(int);\n')
            (p/'esp_log.h').write_text('#define ESP_LOGI(...) ((void)0)\n')
            (p/'freertos/FreeRTOS.h').write_text('typedef int portMUX_TYPE;\n#define portMUX_INITIALIZER_UNLOCKED 0\n#define portENTER_CRITICAL(p) ((void)p)\n#define portEXIT_CRITICAL(p) ((void)p)\n')
            code='#include "'+str(ROOT/'firmware/module_brain/jr_brain.c')+'"\n'+r'''
#include <assert.h>
static int stop_result,stop_calls;static jr_mode_t mode;
static bool running;static int off_events;
const char *esp_err_to_name(int e){(void)e;return "stub";}
void jr_usb_terminal_emit(const char *s){if(strstr(s,"event=autonomous_off"))off_events++;}
bool jr_face_set_temporary_expression(const char *e,uint32_t ms){(void)e;(void)ms;return true;}
void jr_face_increment_command_count(void){}
jr_mode_t jr_mode_get(void){return mode;}
jr_mode_t jr_mode_set(jr_mode_t next,const char *r){(void)r;jr_mode_t old=mode;mode=next;return old;}
int jr_voice_start(jr_voice_wake_cb_t cb){(void)cb;running=true;return ESP_OK;}
int jr_voice_stop(void){stop_calls++;if(!stop_result)running=false;return stop_result;}
void jr_voice_get_status(jr_voice_status_t *s){memset(s,0,sizeof(*s));s->running=running;}
int main(void){
 assert(jr_brain_set_enabled(true)==ESP_OK && mode==JR_MODE_AUTONOMOUS);
 stop_result=ESP_ERR_TIMEOUT;
 assert(jr_brain_set_enabled(false)==ESP_ERR_TIMEOUT);
 assert(jr_brain_enabled() && brain_state==JR_BRAIN_STOPPING);
 assert(mode==JR_MODE_AUTONOMOUS && running && off_events==0);
 assert(jr_brain_set_enabled(true)==ESP_ERR_INVALID_STATE);
 stop_result=ESP_OK;
 assert(jr_brain_set_enabled(false)==ESP_OK);
 assert(!jr_brain_enabled() && brain_state==JR_BRAIN_OFF && !running);
 assert(mode==JR_MODE_IDLE && off_events==1 && stop_calls==2);
 assert(jr_brain_set_enabled(false)==ESP_OK && stop_calls==2);
}
'''
            (p/'test.c').write_text(code)
            r=subprocess.run(['gcc','-std=c11','-fsanitize=undefined','-I',str(p),'-I',str(ROOT/'firmware/module_brain'),'-I',str(ROOT/'firmware/module_face'),'-I',str(ROOT/'firmware/core'),str(p/'test.c'),'-o',str(p/'test')],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stderr)
            r=subprocess.run([str(p/'test')],capture_output=True,text=True)
            self.assertEqual(r.returncode,0,r.stderr)
