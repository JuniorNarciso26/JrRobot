# V2.2 — integração WakeNet, vTTS e BabyTalk

Versão promovida para **`develop`**, firmware **`JrBot_V2.2`** (29/11/2026).
A branch `test/voice-unified` permanece como referência do teste `6617472a`.
Os logs históricos usam o nome anterior `JrBot_V2.2_VOICE_UNIFIED`.
Criada a partir de `main` V2.1 (`cb3c004`) e incorporando o teste BabyTalk/painel
aprovado (`4c065844`). As branches aprovadas permanecem preservadas.

## Conferência da promoção e compatibilidade do painel

A comparação de `6617472a` (teste anterior) com `9a17facb` (develop promovida)
confirmou fontes idênticas para HTTPS, Live, câmera, WakeNet, BabyTalk, TTS,
partições, dependências e preparadores de modelos/certificado. O instalador de
`develop` seleciona o mesmo `b-voice-unified`, sdkconfig e as três opções CMake.
As mudanças da promoção foram identificação da versão, seleção desse perfil
para develop, documentação e teste de instalação.

Havia uma pendência anterior no painel do PC: `currentFirmware()` não aceitava
nomes que começam com `JrBot_V2.`. Isso afetava tanto o nome curto V2.2 quanto
V2.1 e o antigo V2.2_VOICE_UNIFIED. A lista foi corrigida, mantendo a exigência
JRBOT-HW-04 e a rejeição de nomes desconhecidos. O teste Node usa a função real.

Para carregar a correção do painel: encerre o painel anterior, execute
`.\INSTALAR.bat panel`, selecione develop e reconecte Serial. Essa ação atualiza
o código do PC e abre o painel; não compila nem grava o ESP32.

Essa correção não modifica o firmware nem o HTTPS. O erro `-0x7280` do log 87
ocorre antes das rotas HTTP e significa encerramento durante o handshake. O
log sozinho não identifica o cliente/motivo. Fontes iguais no Git não garantem
certificado ou sdkconfig locais iguais: esses arquivos são gerados no PC.

### Diagnóstico da falha em jrbot.local

O preparador atual reutiliza o cabeçalho HTTPS por marcadores de texto; não
valida vencimento, SAN ou correspondência entre chave e certificado. É uma
lacuna da validação, sem comprovar defeito no certificado instalado. Não houve
troca automática de certificado nem alteração de TLS para investigar o log 87.

No PowerShell, execute `.\INSTALAR.bat https 192.168.15.57` e escolha develop.
Substitua o IP caso a placa informe outro em `JR_STATUS`. O instalador atualiza
o código e usa o Python ESP-IDF já instalado; não prepara modelos, não compila,
não grava e não usa a porta Serial. O modo também aceita `https` sem IP.

O relatório `JrBot-https-diagnostico.json`, na raiz do projeto e ignorado pelo
Git, compara o certificado local com o realmente servido pelo robô. Inclui
resolução mDNS, fases TCP/TLS/HTTP, TLS padrão e TLS 1.2, datas UTC, SAN,
correspondência com a chave local e impressão SHA-256. O IP direto mantém SNI e
Host `jrbot.local`, evitando confundir falha de mDNS com nome de certificado.
Somente GET `/status` é enviado; nenhuma configuração do robô é alterada.

A sonda desativa a validação de confiança apenas na própria conexão para
inspecionar certificados rejeitados; não modifica a confiança do Windows ou do
navegador. TLS e HTTP funcionando na sonda não comprovam confiança no navegador.
Um certificado diferente do local pode indicar outra gravação, outra placa ou
material local alterado; datas dependem do relógio do PC. O JSON não contém a
chave privada, PEM ou a resposta completa de status. Envie esse relatório e o
código exato do erro exibido no navegador para concluir a causa.

## Encerramento da etapa de voz e promoção

O responsável pelo projeto aprovou encerrar esta primeira etapa da V2.2 e
promover a integração para develop. A main V2.1 não foi alterada; o branch
paralelo de Wi-Fi Direct não foi incorporado naquela promoção. Posteriormente,
em 29/11/2026, `test/wifi-direct` foi integrado ao develop por solicitação do
responsável, preservando a V2.2 e pausando a investigação de memória da Live.
Veja [conexão direta](04-firmware-development/WIFI_DIRECT_TEST.md).

### Funcionalidades desta versão

- WakeNet “Olá ESP”, bip de confirmação e expressão Love no OLED.
- Captura em inglês com BabyTalk, texto no log do painel e aliases happy/sad.
- Janela de captura configurável no painel de 1 a 5 s, em passos de 0,5 s;
  a configuração vale até reiniciar. A precisão continua limitada pelo modelo.
- TTS pt-BR com modelos S/M e reprodução progressiva; pausa/retomada da escuta
  para fala manual. A saudação automática permanece removida.
- Alternância de motores, liberação da câmera para a fase de voz, buffers
  de staging de 20+20+8 KiB e confirmação de encerramento da tarefa de escuta.
- Diagnósticos de memória, versão/commit e envio da Live preservados.

### Evidência e limitações preservadas

O log 83 confirmou duas inferências de 5 s em ~1,07 s com os três buffers em
RAM interna e retorno ao WakeNet. O TTS completou 17,64 s de áudio. O log 86
confirmou a retirada do pacing que regrediu: QVGA ficou em ~8,5 FPS no envio,
VGA em ~2,4 FPS. Persistiram 170 descartes por fila e 32 erros de memória do
transporte. FPS de envio não prova renderização; esses testes são trechos,
não uma garantia de desempenho em qualquer rede. O JSON posterior à Live
registrou ~95 KB internos livres e ~7,7 MB de PSRAM livre.

A otimização do comunicador/Live V1 foi **adiada** para priorizar a evolução
V2 de voz. Esta promoção não declara a Live corrigida, nem melhora a precisão
do reconhecimento. Nenhuma alteração adicional de fluxo, qualidade ou memória
foi incluída ao promover o código.

### Instalação em develop

Execute `INSTALAR.bat` (PowerShell: `.\INSTALAR.bat`), escolha **develop** e a
porta. O caminho unificado usa ESP-IDF 6.1, prepara os dois motores e grava
aplicação + WakeNet + BabyTalk, com os verificadores de tamanho/hash e SIMD.
Depois confirme `version=JrBot_V2.2` e o commit no painel/Serial. Compilação
completa e gravação são executadas no computador com ESP-IDF e a placa.

As seções abaixo preservam a investigação e os testes que levaram a esta versão.

## Correção após o log 85 — recuperar o fluxo anterior

O teste físico de `9cfdbb24` reprovou o pacing/retry experimental: o intervalo
chegou a 250 ms nos dois perfis. QVGA terminou com 39 quadros aceitos em 21960 ms
(~1,78 FPS), 46 erros de envio e 656 tentativas. VGA terminou com 27 quadros em
17727 ms (~1,52 FPS), 42 erros e 721 tentativas. O limite de 250 ms já restringia
as tentativas de captura a ~4/s; falhas de envio reduziram ainda mais as imagens
completas. Menos mensagens de descarte não significou mais fluidez.

- Remove a espera/repetição e o pacing adaptativo, recuperando o envio e os
  intervalos de captura da versão `61190288`. A recuperação por sequência zero
  continua descartando qualquer JPEG incompleto; parar no meio de um envio não
  conta esse quadro como concluído.
- Mantém os buffers BabyTalk de 20 KiB, a confirmação de parada, as correções de
  sinalização e os registros de memória. Nenhuma funcionalidade é removida.
- `VIDEO_FLOW policy=baseline` e `VIDEO_FLOW_END policy=baseline` informam quadros,
  erros, `full_drops` (fila cheia), `no_memory` (falta de memória do transporte)
  e FPS aceito. Não incluem espera artificial nem crescimento de intervalo.
- O log 85 registrou 10 erros `no_memory` (1 VGA, 9 QVGA). Durante a Live havia
  cerca de 26 KB livres internamente; isso não garante sucesso de
  toda alocação do transporte. O JSON tem amostras antes/depois da Live, não
  durante ela. Não é possível atribuir o pico a um componente só com essas amostras.
- Validação imediata: reiniciar, autônomo/TTS desligados, uma aba de Live,
  QVGA 320x240 por 30 s, encerrar e exportar log/JSON. Primeiro confirmar retorno
  ao comportamento anterior; depois investigar memória/DMA e vazão separadamente.

Os testes host confirmam envio sem espera quando a fila enche, recuperação do
remontador JS no JPEG seguinte e interrupção durante um quadro, além da proteção
de sinalização. A recuperação física de FPS ainda precisa ser confirmada no ESP32.

## Histórico — revisão de fluxo 9cfdbb24 (rejeitada no log 85)

O log 84 confirmou main V2.1 `cb3c0048` com a mesma saturação de transporte.
No trecho QVGA entre contadores de quadros: main ~6,4 FPS, V2.2 `61190288`
~8,1 FPS. Durações e imagens diferem; isso não é benchmark controlado.
Os retornos `VIDEO_DC_SEND_ERROR ret=-2` também indicam falta de memória do
transporte (5 no log 84, 1 no log 83), além dos avisos de fila cheia. A ausência
literal de `ESP_ERR_NO_MEM` não significa que não houve esse tipo de falha.

### Alteração para comparação

- Mantém resolução, qualidade JPEG, FPS alvo, áudio, tamanho dos pacotes e filas.
- Em `WOULD_BLOCK`, espera 10 ms e repete **a mesma parte** da imagem. A janela
  para essas tentativas é 200 ms por quadro; outros erros não são repetidos.
  Encerrar a sessão interrompe as tentativas. Não conta quadro parcial como enviado.
- O intervalo de captura cresce 20 ms sob pressão, até 250 ms. Após 10 quadros
  sem pressão, diminui 10 ms em direção ao intervalo do perfil. O FPS efetivo
  pode diminuir para manter imagens completas e limitar fila/latência.
- `VIDEO_FLOW` a cada 5 s informa FPS aceito pelo transporte, total de quadros,
  erros de envio, tentativas e intervalo atual; `HEAP stage=video_flow` registra
  a memória. `VIDEO_FLOW_END` informa o total ao encerrar. Esses números não
  comprovam recepção/renderização no navegador; comparar também o FPS da tela.
- A sinalização do navegador é processada em sequência, remove candidatos UDP
  duplicados e deixa de enviar candidatos TCP (o peer está configurado sem TCP).
  A identificação de sessão impede trabalho assíncrono antigo de afetar uma nova Live.
- O envio de SDP/candidatos no firmware é protegido pelo mutex da sessão; uma
  mensagem após fechamento retorna HTTP 409, preservando HTTP 500 para falhas
  efetivas do peer ativo. O limite de candidatos permanece 4.

### Teste na placa

1. Reinstale `test/voice-unified` pelo INSTALAR, confira o novo commit no status,
   reinicie, conecte Serial e use apenas uma aba de Live.
2. Deixe autônomo e TTS desligados. Registre memória em repouso e tire uma foto.
3. Teste VGA 640x480 por 60 s; encerre, aguarde 15 s e registre memória.
4. Teste QVGA 320x240 por 60 s e repita o encerramento. Depois, reabra a Live
   para verificar mensagens atrasadas; teste áudio nos dois sentidos.
5. Exporte log completo e JSON de memória, incluindo amostras durante a Live.
   Compare `VIDEO_FLOW`, descartes, FPS do navegador e menor margem de RAM/DMA.

Testes host executam o emissor C e o remontador JS reais, simulando fila cheia
no meio do JPEG, recuperação, saturação permanente e parada durante a espera.
Também exercitam o mutex C e o JS real para duplicatas, cancelamento durante
negociação, mensagens em sequência e eventos antigos de DataChannel. A compilação
Xtensa e o ganho físico dependem do instalador e do teste na placa.

## Revisão após o log 82 — teste pendente na placa

- Staging reduzido de 30+30 KiB para **20+20 KiB**, com tiles de 8 KiB:
  49152 bytes no total, 20 KiB a menos. O preparador verifica todos os grupos
  de pesos do modelo (máximo de 10240 bytes). O modelo e os kernels SIMD são
  preservados. Cada buffer ainda pode usar PSRAM quando não couber internamente.
- A parada retorna timeout se a tarefa ainda estiver ativa após 4 segundos.
  Nesse caso registra `autonomous_stop_pending`, mantém `stopping` e recusa
  iniciar a Live ou religar a escuta. Aguarde a inferência terminar e solicite
  desligar novamente para confirmar a liberação; não há exclusão forçada da tarefa.
- A rotina de envio de vídeo permanece nesta revisão: o ajuste de fluxo será
  medido separadamente para não misturar a avaliação da memória da escuta.
- Teste três ciclos: Live por 30 s → encerrar → autônomo → Olá ESP → happy/sad
  → fala manual no painel. Confira `JR_STT_BUFFER bytes=20480`, localização
  internal/psram, `JR_STT_TIME`, retorno ao WakeNet e ausência de falha de memória.
  Também teste desligar durante a inferência e tentar iniciar a Live em seguida.
- Testes no computador cobrem timeout da tarefa real, estado de parada/repetição,
  preparação do modelo e regressões TTS. Não substituem build Xtensa nem medem
  a latência no ESP32. A V2.2 permanece experimental.

## Instalar e validar

1. Feche painel/monitor que use a porta COM. Execute `INSTALAR.bat`
   (PowerShell: `.\INSTALAR.bat`), escolha **develop** e a porta.
2. O instalador prepara as mesmas fontes/modelos fixados de vTTS e BabyTalk,
   configura um build próprio, compila, confere os tamanhos reais e grava
   aplicação + WakeNet + BabyTalk. Não há cópia manual de modelos.
3. No painel, conecte Serial USB e confira versão e commit. Com o autônomo
   desligado, teste a fala manual já aprovada, inclusive os modelos Lite e Quality.
4. Ative o modo autônomo. Fale **“Olá ESP”** e aguarde o **bip**.
   A saudação falada automática foi removida; a reação Love por 3 s é preservada.
   A síntese TTS manual coordena pausa e retomada da escuta.
5. Depois de **JR_STT_LISTENING: FALE AGORA**, fale em inglês. A janela continua
   ajustável de 1 a 5 segundos no painel (5 s por padrão). Procure `JR_STT_TEXT`, `JR_STT_COMMAND` e o retorno ao WakeNet.
6. Repita algumas vezes. Os aliases happy/sad do teste aprovado continuam ativos.
   Teste desligar e religar o autônomo. Com a voz aguardando o despertar ou com
   o autônomo desligado, teste câmera, OLED, Wi-Fi/painel e Live separadamente.
7. Envie o log e, se a compilação terminar, o arquivo
   `firmware/b-voice-unified/voice_unified_budget.json` com os tamanhos reais.

Não há palavras novas nem novas ações nesta etapa. A síntese de textos longos,
configurações de voz S/M, painel, Wi-Fi, câmera e Live continuam no código.
O objetivo deste build é validar sua coexistência: a compilação Xtensa e o
funcionamento físico do conjunto ainda não foram confirmados neste ambiente.
Para voltar à aplicação aprovada, reinstale `main` pelo instalador.

## Flash: aproveitar espaço antes reservado

O layout anterior reservava 11 MiB para a aplicação e 4 MiB para WakeNet,
deixando pouco espaço para acrescentar BabyTalk. Isso não significava que
todas as partições estivessem ocupadas por dados. A inspeção da fonte oficial
ESP-SR encontrou aproximadamente 800 KiB de dados para o modelo Olá ESP;
o binário produzido pela versão 2.6.2 instalada é conferido após cada build.

| Partição | Início | Capacidade |
|---|---|---|
| Aplicação com os dois modelos TTS S/M e léxico | 0x10000 | 8 MiB |
| WakeNet `model` | 0x810000 | 1984 KiB |
| BabyTalk `stt_model` | 0xA00000 | 6 MiB |

O final é 0x1000000, exatamente 16 MiB. Não há OTA. NVS permanece em 0x9000;
não se acrescenta erase_flash. O BabyTalk original tem 5991232 bytes e seu hash
continua validado. Fontes upstream permanecem fixadas nas revisões aprovadas.

A redução da partição da aplicação precisa ser confirmada pelo binário gerado:
`check_voice_unified.py` verifica as três imagens reais e seus offsets em
`flasher_args.json`, capacidade e limites, e recusa imagem ausente/maior antes
de qualquer gravação. O verificador SIMD do vTTS também continua obrigatório.
Se a imagem combinada exceder 8 MiB, o instalador para com o tamanho encontrado;
a estimativa inicial não substitui essa medição. Nenhum modelo TTS foi removido.

## RAM: alternar motores e devolver buffers

- Durante espera: WakeNet ativo; BabyTalk mantém só o PCM de 160000 bytes na
  PSRAM, sem seu modelo aberto nem arena SIMD reservada em RAM interna.
- Após despertar: fecha o microfone, dá o bip, destrói a instância WakeNet e
  suspende a câmera, liberando seus buffers DMA se ela estava inicializada.
- A confirmação do despertar usa apenas bip, sem chamar TTS nem gerar o cache
  da saudação. O TTS manual mantém seus dois modelos e a liberação de buffers
  aprovada; não há prewarm concorrente com a escuta.
- Captura 5 s com ganho 1x. Fecha o microfone antes de abrir/inferir BabyTalk.
- O runtime integrado usa três alocações separadas (20+20+8 KiB), preferindo
  SRAM interna e recorrendo à PSRAM. `JR_STT_BUFFER` informa tamanho e escolha.
  O provider de arena única de 73728 bytes pertence à implementação anterior
  e permanece disponível apenas como código de suporte; não é usado no integrado.
- A instância BabyTalk é fechada após cada inferência, inclusive em falha ou
  cancelamento. O modelo permanece mapeado em flash; o helper de inferência
  do upstream pode manter sua tarefa/semafóros entre interações.
- Recria o WakeNet, reabre o microfone e libera a câmera para novas consultas.
  Capturas da câmera durante a interação de voz retornam indisponível/ocupado;
  não disputam a arena interna do reconhecimento. Uma foto em andamento pode
  adiar a reserva por até 500 ms; se continuar ocupada, essa captura de voz é pulada.

A configuração experimental usa data cache de 32 KiB em vez de 64 KiB para
disponibilizar mais SRAM. Isso pode aumentar o tempo de inferência e precisa
ser medido. O watchdog de tarefas continua desativado neste experimento como
no teste BabyTalk; o build está isolado de sdkconfig/build da `main`.
Antes da inferência, exige ao menos 32 KiB internos livres e um bloco de 8 KiB
para recursos internos. A arena maior pode usar PSRAM. Sem a margem mínima,
registra `JR_STT_ERROR stage=memory` e retoma WakeNet.

`JR_VOICE_PHASE` informa as transições e memória livre antes da captura;
a saudação automática não é mais executada. Falha de captura não é transcrita.
Sem recuperação de WakeNet/microfone,
a tarefa encerra com erro visível em status, em vez de anunciar escuta ativa.

## Validação local e limites

Testes em host compilam o C real dos aliases, captura e inferência controlada,
incluindo as variantes com motor persistente e sob demanda. Testam cancelamento,
falha de leitura e contador dos rostos. O pool C real é testado para alocação
adiada, tamanho exato e devolução/reutilização. O verificador de flash é testado
com o modelo BabyTalk real, imagens grandes demais e arquivos ausentes. Também
há regressão do script oficial ESP-IDF que descobre dependências CMake.
O ciclo real de resposta WakeNet também é compilado em host com doubles dos
drivers/motores: confirma a ordem de liberação e restauração em sucesso e
falha de captura.

Esses testes não executam os kernels Xtensa, os drivers da placa ou os motores
juntos. Ainda é necessário confirmar tamanho final da aplicação, inicialização,
latência, memória após várias interações, recuperação da câmera e funcionamento
Live no hardware. Não é promoção para `main` nem declaração de estabilidade.

### Resultado físico e ajuste após o log 62

O firmware integrado foi instalado e executou WakeNet, bip, saudação TTS e
captura, mas o BabyTalk não chegou à inferência: `internal=96047`,
`largest=31744`, `need=73728`. Isso comprova fragmentação/limitação do bloco
contínuo, sem comprovar interferência acústica da saudação, que terminou antes
da captura. A saudação foi retirada a pedido do usuário. O pool agora pode
usar PSRAM nessa situação, mantendo TTS no firmware. Os testes C reproduzem
os valores desse log, confirmam a escolha da PSRAM e asseguram que o ciclo
não chama a saudação. A correção ainda precisa ser validada na placa.

## Ajuste de desempenho e fala manual — após o log 71

O log 71 confirmou `happy` e duas mudanças de rosto, mas as sete inferências
levaram 13,75–14,23 s, sempre com a arena na PSRAM. Com a captura de 5 s, o
ciclo passava de 19 s. A memória não esgotou; o maior bloco interno ficou em
31744 bytes. O uso de PSRAM resolveu capacidade, mas não atendeu à latência.

A integração agora gera uma cópia adaptada do driver MMRT fixado, mantendo o
clone original intacto e os kernels assembly sem alteração:

- Staging por núcleo: **20 KiB + 20 KiB**, tiles: **8 KiB**, alocados separadamente.
  Cada bloco cabe nos 31 KiB observados; a alocação real depende do heap no momento.
- `JR_STT_BUFFER bytes=... memory=internal/psram ok=...` registra cada bloco.
  A meta do teste é ver os três em `internal`; falhas internas ainda podem usar PSRAM.
- A preparação verifica todos os grupos de pesos 1x1 do modelo fixado: maior grupo
  10240 bytes, dentro do novo staging. O agrupamento já é calculado pelo driver
  a partir do tamanho disponível. Nenhum peso/vocabulário é alterado.
- Streaming antecipado de pesos desabilitado nessa cópia, pois seu ring assumia
  buffers de 32 KiB. Já não era usado nas janelas atuais de 5 segundos.
- Auxiliar CPU0 usa a opção cooperativa do upstream (prioridade 1). O chamador
  também baixa para 1 só durante inferência e restaura a prioridade ao terminar.
- `JR_STT_TIME` inclui frontend (`fe_ms`), modelo (`model_ms`) e decodificação.

A fala manual continua iniciando desligada: ative-a no painel e encerre a Live.
Ao clicar em falar com o autônomo ativo, o trabalho é enfileirado. A tarefa TTS
pede uma pausa, aguarda até 25 s por uma inferência/captura já iniciada, e só
sintetiza quando o reconhecimento liberar o microfone e seus modelos/buffers.
Depois libera a pausa e WakeNet retorna. Não altera o estado escolhido pelo usuário:
se desligar o autônomo, ele não é religado pela fala. Timeout de pausa falha sem
iniciar síntese. A Live continua tendo uso exclusivo dos recursos de áudio.

Verifique `JR_VOICE_PAUSED`, `JR_TTS done` e `JR_VOICE_RESUMED`. Compare o mesmo
comando, distância e janela com os 14 segundos anteriores. Depois teste fala manual
com autônomo ligado/desligado, desligar o modo durante uma fala, câmera e Live.
O objetivo é integrar funções com alternância segura, não executar todos os motores
simultaneamente. A captura continua em 5 s para comparar uma mudança por vez.

Testes em host verificam preparação/limites do modelo, prioridade restaurada,
captura, aliases, ciclo de WakeNet, handshake/timeout da pausa e TTS real com
inferência/I2S simulados, incluindo fala manual coordenada e falha de pausa.
Ainda não há compilação Xtensa nem medida da nova latência no hardware.

## Duração ajustável da captura no painel

No **Modo autônomo / voz**, use **Tempo de captura (segundos)** e **Aplicar tempo**.
Aceita 1 a 5 segundos, com passos de 0,5; **Consultar tempo** lê o valor da placa.
O padrão após reiniciar é 5 s; o ajuste vale até reiniciar o robô, sem nova instalação.
Uma gravação já iniciada mantém sua duração; o novo valor vale na próxima captura.
O buffer máximo continua de 5 s, mas a inferência recebe apenas as amostras gravadas.
O prazo ainda é fixo, não há encerramento automático por silêncio nesta configuração.

Protocolo Serial/HTTP de comandos: `stt_window` consulta; `stt_window 2000` aplica
2 s. Resposta: `JR_OK stt_window_ms=2000 ... persistence=until_restart`.
`JR_STT_LISTENING` informa `window_ms` usado; `JR_STT_CAPTURED` informa as amostras.
Teste 2 s para palavras isoladas e aumente caso a fala não caiba inteira na janela.

O log 72 mediu transcrição entre 1,71 e 1,74 s, contra cerca de 14 s no log 71.
Os dois primeiros buffers ficaram internos e o terceiro ainda foi para PSRAM.
A comparação entre tempos de captura deve considerar que a inferência também
recebe menos áudio quando a janela diminui. Testes C verificam as durações,
limites e alteração durante captura, tanto no motor persistente quanto sob demanda.

## Live — comparação com main e correção após o log 74

A comparação da base `ec5ba3ae` com `main` (`cb3c004`) confirmou que
`jr_webrtc_audio.c` e `sdkconfig.defaults` eram iguais: pilhas peer=25 KiB,
microfone=8 KiB, reprodução=12 KiB, mesmos codecs e caminho I2S. A integração
acrescentou consumo estático, configuração de cache e o helper BabyTalk que
persiste após a inferência. A câmera também retém buffers quando inicializada.
Isso mudou o orçamento da aplicação, sem demonstrar alteração do algoritmo Live.

No log, `esp_peer_open` terminou e a falha seguinte foi `ESP_ERR_NO_MEM` antes
de `esp_peer_new_connection`: uma das três criações de tarefa. O erro genérico
não distinguia qual. Fotos VGA/XGA e TTS manual funcionaram. O mínimo histórico
interno chegou a 8236 bytes, com heap DMA em 448 bytes, embora houvesse PSRAM livre.
Esses mínimos não são uma medição exata do ponto da falha.

Na integração, as pilhas do microfone e reprodução passam para PSRAM pela API
oficial `xTaskCreatePinnedToCoreWithCaps`; sua liberação usa `vTaskDeleteWithCaps`.
Tamanhos, prioridades, afinidades e a pilha interna de peer/TLS foram preservados.
A configuração permite pilhas externas e alocação estática; os TCBs permanecem
internos. Os buffers DMA continuam sob responsabilidade do driver I2S. A mudança
retira 20 KiB de pilhas da RAM interna em comparação ao caminho anterior.
Fora do build unificado, o caminho original de criação/liberação é preservado.

`HEAP stage=after_peer_task/after_mic_task/after_audio_tasks` permite acompanhar
as alocações; falhas distinguem `peer_task`, `mic_task` e `playback_task`.
Ainda é necessário confirmar se a margem liberada basta para toda a sessão,
TLS, áudio e vídeo; os testes de host não executam esses drivers e bibliotecas.

Teste na placa: Live com câmera/áudio e autônomo desligado; encerrar; executar
escuta e rostos; reabrir a Live; encerrar e testar TTS; reabrir e encerrar a Live
novamente. Enviar log e memória. Critérios: `SESSION_START`, conexão efetiva,
frames avançando, áudio bidirecional e liberação dos recursos ao encerrar.
Não se declara a Live corrigida no hardware antes desse teste.

Referência da API: https://docs.espressif.com/projects/esp-idf/en/release-v6.1/esp32s3/api-reference/system/freertos_additions.html
