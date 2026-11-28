#!/usr/bin/env python3
"""Prepare combined application using the two already pinned voice engines."""
from pathlib import Path
import argparse
import struct
import prepare_babytalk_panel as baby
ROOT=Path(__file__).resolve().parents[1]
def adapt_runtime(source, destination=None):
    destination=destination or ROOT/'firmware/vendor/babytalk'
    destination.mkdir(parents=True,exist_ok=True)
    # Check every 1x1 input group before reducing staging capacity.
    blob=(source/'models/citrinet256_int4.mmrt').read_bytes()
    header=struct.unpack_from('<16I',blob)
    max_group=0
    for i in range(header[3]):
        op=header[7]+28*i
        if blob[op]==2:
            tensor=struct.unpack_from('<H',blob,op+12)[0]
            channels=struct.unpack_from('<H',blob,header[6]+4*tensor)[0]
            max_group=max(max_group,channels*16)
    if not 0<max_group<=20*1024: raise RuntimeError('Modelo excede staging interno de 20 KiB')
    text=(source/'mmrt/mmrt_s3.c').read_text()
    replacements={
        '#define W_STAGE_BYTES (32 * 1024)':'#define W_STAGE_BYTES (20 * 1024)',
        'int mmrt_s3_stream_max_T = 250;':'int mmrt_s3_stream_max_T = 0;',
    }
    for old,new in replacements.items():
        if text.count(old)!=1: raise RuntimeError('Adaptador MMRT incompatível: '+old)
        text=text.replace(old,new)
    # Explicit per-buffer allocation instead of the single 72 KiB provider.
    engine=destination/'stt_engine.c'
    content=engine.read_text()
    old='    mmrt_s3_set_buffer_provider(pool_get, pool_put);'
    if content.count(old)!=1: raise RuntimeError('Provider MMRT incompatível')
    engine.write_text(content.replace(old,'    mmrt_s3_set_buffer_provider(NULL, NULL);'),encoding='utf-8')
    # Preserve a PSRAM fallback per buffer, with an observable memory choice.
    helper='''static void *jr_stage_alloc(size_t bytes) {
    void *p=heap_caps_aligned_alloc(16,bytes,MALLOC_CAP_INTERNAL);
    const char *where="internal";
    if (!p) { p=heap_caps_aligned_alloc(16,bytes,MALLOC_CAP_SPIRAM); where="psram"; }
    printf("JR_STT_BUFFER bytes=%u memory=%s ok=%d\\n",(unsigned)bytes,where,p!=NULL);
    return p;
}
'''
    text=text.replace('#include "esp_heap_caps.h"','#include "esp_heap_caps.h"\n#include <stdio.h>\n'+helper)
    for size in ('W_STAGE_BYTES','2 * TILE * TILE_C'):
        text=text.replace(f'heap_caps_aligned_alloc(16, {size}, MALLOC_CAP_INTERNAL)',f'jr_stage_alloc({size})')
    (destination/'mmrt_s3.c').write_text(text,encoding='utf-8')
    print('[OK] MMRT staging 20+20+8 KiB; max weight group:',max_group,'bytes; cooperative helper')

def prepare(source=None):
    source=source or baby.source_tools.ensure_source()
    baby.prepare(source)
    adapt_runtime(source)
    config=ROOT/'firmware/sdkconfig.voice-unified'
    baby.configure(config,partition='partitions_voice_unified.csv')
    # A 32 KiB data cache returns 32 KiB of SRAM to the application. Measure
    # the latency tradeoff on hardware; keep 64-byte cache lines for SIMD weights.
    text=config.read_text().replace('CONFIG_ESP32S3_DATA_CACHE_64KB=y','# CONFIG_ESP32S3_DATA_CACHE_64KB is not set').replace('# CONFIG_ESP32S3_DATA_CACHE_32KB is not set','CONFIG_ESP32S3_DATA_CACHE_32KB=y')
    for key in ('CONFIG_FREERTOS_TASK_CREATE_ALLOW_EXT_MEM','CONFIG_FREERTOS_SUPPORT_STATIC_ALLOCATION'):
        lines=[line for line in text.splitlines() if not line.startswith(key+'=') and line!=f'# {key} is not set']
        text='\n'.join(lines)+f'\n{key}=y\n'
    config.write_text(text,encoding='utf-8')
    print('[OK] Unified voice: vTTS S+M, WakeNet, BabyTalk; dynamic SRAM and 16 MiB layout.')
if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source',type=Path)
    args=parser.parse_args()
    try: prepare(args.source.resolve() if args.source else None)
    except (OSError,RuntimeError,baby.source_tools.subprocess.CalledProcessError) as exc:
        parser.exit(1,'[ERRO] '+str(exc)+'\n')
