"""Compile the actual Live I/O task allocator in both supported build modes."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[2]

@unittest.skipUnless(shutil.which('gcc'),'host compiler required')
class LiveStackTest(unittest.TestCase):
    def test_stack_sizes_caps_failures_and_matching_deletion(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder=Path(tmp);(folder/'freertos').mkdir()
            (folder/'freertos/FreeRTOS.h').write_text('#pragma once\n#include <stddef.h>\ntypedef int BaseType_t;\ntypedef unsigned UBaseType_t;\ntypedef void *TaskHandle_t;\ntypedef void (*TaskFunction_t)(void*);\n#define pdPASS 1\n#define pdFAIL 0\n')
            (folder/'freertos/task.h').write_text('#pragma once\n#include "FreeRTOS.h"\nBaseType_t xTaskCreatePinnedToCore(TaskFunction_t,const char*,unsigned,void*,unsigned,TaskHandle_t*,int);\nvoid vTaskDelete(TaskHandle_t);\n')
            (folder/'freertos/idf_additions.h').write_text('#pragma once\n#include "task.h"\nBaseType_t xTaskCreatePinnedToCoreWithCaps(TaskFunction_t,const char*,unsigned,void*,unsigned,TaskHandle_t*,int,unsigned);\nvoid vTaskDeleteWithCaps(TaskHandle_t);\n')
            (folder/'esp_heap_caps.h').write_text('#define MALLOC_CAP_SPIRAM 4\n#define MALLOC_CAP_8BIT 2\n')
            (folder/'test.c').write_text(r'''
#include <assert.h>
#include <string.h>
#include "jr_live_io_task.h"
static int created,deleted,fail;
static void body(void *p){(void)p;}
static int check(TaskFunction_t fn,const char *name,unsigned bytes,void *params,unsigned priority,TaskHandle_t *handle,int core){
 assert(fn==body && params==NULL && priority==7 && core==0);
 assert((!strcmp(name,"mic") && bytes==8192) || (!strcmp(name,"play") && bytes==12288));
 ++created;if(fail)return pdFAIL;*handle=(void*)1;return pdPASS;
}
#if JRBOT_WITH_VOICE_UNIFIED
BaseType_t xTaskCreatePinnedToCoreWithCaps(TaskFunction_t fn,const char*n,unsigned bytes,void*p,unsigned prio,TaskHandle_t*h,int core,unsigned caps){assert(caps==6);return check(fn,n,bytes,p,prio,h,core);}
void vTaskDeleteWithCaps(TaskHandle_t t){assert(!t);++deleted;}
#else
BaseType_t xTaskCreatePinnedToCore(TaskFunction_t fn,const char*n,unsigned bytes,void*p,unsigned prio,TaskHandle_t*h,int core){return check(fn,n,bytes,p,prio,h,core);}
void vTaskDelete(TaskHandle_t t){assert(!t);++deleted;}
#endif
int main(void){TaskHandle_t handle=NULL;
 assert(jr_live_io_create(body,"mic",8192,7,&handle,0)==pdPASS && handle);jr_live_io_delete();
 assert(jr_live_io_create(body,"play",12288,7,&handle,0)==pdPASS);jr_live_io_delete();
 fail=1;handle=NULL;assert(jr_live_io_create(body,"mic",8192,7,&handle,0)==pdFAIL && !handle);
 assert(created==3 && deleted==2);
}
''')
            for unified in (0,1):
                r=subprocess.run(['gcc','-std=c11','-Wall','-Wextra','-Werror','-fsanitize=undefined',
                    f'-DJRBOT_WITH_VOICE_UNIFIED={unified}','-I',str(folder),'-I',str(ROOT/'firmware/module_audio'),
                    str(folder/'test.c'),'-o',str(folder/'test')],capture_output=True,text=True)
                self.assertEqual(r.returncode,0,r.stderr)
                r=subprocess.run([str(folder/'test')],capture_output=True,text=True)
                self.assertEqual(r.returncode,0,r.stderr)

if __name__=='__main__':unittest.main()
