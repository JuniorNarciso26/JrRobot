@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 65001 >nul

rem ============================================================
rem JRBOT - ATUALIZADOR / BUILD / FLASH / PAINEL
rem O menu lista dinamicamente todas as branches remotas ativas
rem ============================================================

if /i "%JRBOT_SYNC_DONE%"=="1" goto local_entry

if /i not "%~1"=="--runner" (
    set "RUNNER=%TEMP%\JrBot_Instalar_Runner.bat"
    copy /y "%~f0" "!RUNNER!" >nul
    call "!RUNNER!" --runner "%~dp0" "%~1" "%~2"
    exit /b !ERRORLEVEL!
)

set "REPO_URL=https://github.com/JuniorNarciso26/JrRobot.git"
set "PROJECT_DIR=%~2"
set "ACTION=%~3"
set "JR_FLASH_PORT=%~4"
if "%ACTION%"=="" set "ACTION=all"

set "CLONE_TEMP=%TEMP%\JrRobot_update"
set "STATUS_TMP=%TEMP%\jrbot_git_status.txt"
set "STATUS_FILTERED_TMP=%TEMP%\jrbot_git_status_filtered.txt"

cd /d "%PROJECT_DIR%"
title JrBot - Atualizador e Instalador
cls
echo ============================================================
echo   JRBOT - ATUALIZADOR / INSTALADOR
echo ============================================================
echo.
echo Branches ativas sao consultadas diretamente no GitHub.
echo Branches archive/* ficam ocultas do menu.
echo.

call :ensure_git
if errorlevel 1 goto updater_failure
call :select_and_sync
if errorlevel 1 goto updater_failure

set "JRBOT_SYNC_DONE=1"
call "%PROJECT_DIR%INSTALAR.bat" "%ACTION%" "%JR_FLASH_PORT%"
exit /b %ERRORLEVEL%

:ensure_git
where git.exe >nul 2>&1
if not errorlevel 1 (
    echo [OK] Git encontrado.
    exit /b 0
)
echo [INFO] Git nao encontrado. Tentando instalar pelo winget...
where winget.exe >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Git nao esta instalado e o winget nao esta disponivel.
    exit /b 1
)
winget install --id Git.Git -e --accept-package-agreements --accept-source-agreements
if errorlevel 1 exit /b 1
set "PATH=%PATH%;%ProgramFiles%\Git\cmd;%ProgramFiles%\Git\bin"
where git.exe >nul 2>&1
if errorlevel 1 (
    echo [ERRO] Git foi instalado, mas ainda nao foi localizado.
    echo Feche esta janela e execute INSTALAR.bat novamente.
    exit /b 1
)
echo [OK] Git instalado.
exit /b 0

:refresh_branch_list
set "BRANCH_COUNT=0"
for /f "tokens=2" %%R in ('git ls-remote --heads "%REPO_URL%" 2^>nul') do (
    set "REMOTE_REF=%%R"
    set "REMOTE_BRANCH=!REMOTE_REF:refs/heads/=!"
    if /i not "!REMOTE_BRANCH:~0,8!"=="archive/" (
        set /a BRANCH_COUNT+=1
        set "BRANCH_!BRANCH_COUNT!=!REMOTE_BRANCH!"
    )
)
if !BRANCH_COUNT! LEQ 0 (
    echo [ERRO] Nenhuma branch ativa foi encontrada no GitHub.
    exit /b 1
)
echo [OK] !BRANCH_COUNT! branch(es) ativa(s) disponivel(is).
exit /b 0

:is_current_active
set "CURRENT_ACTIVE=0"
if not defined CURRENT_BRANCH exit /b 0
for /l %%N in (1,1,!BRANCH_COUNT!) do (
    if /i "!BRANCH_%%N!"=="!CURRENT_BRANCH!" set "CURRENT_ACTIVE=1"
)
exit /b 0

:choose_branch
set "TARGET_BRANCH="
set "CHANNEL="
echo.
echo [GITHUB] Consultando branches ativas...
call :refresh_branch_list
if errorlevel 1 exit /b 1
call :is_current_active

echo.
echo ============================================================
echo   ESCOLHA A VERSAO
echo ============================================================
echo.
for /l %%N in (1,1,!BRANCH_COUNT!) do (
    set "DISPLAY_BRANCH=!BRANCH_%%N!"
    set "BRANCH_NOTE="
    if /i "!DISPLAY_BRANCH!"=="main" set "BRANCH_NOTE= - ultima versao aprovada"
    if /i "!DISPLAY_BRANCH!"=="develop" set "BRANCH_NOTE= - V2.2 voz integrada"
    if /i "!DISPLAY_BRANCH!"=="v1" set "BRANCH_NOTE= - JrBot V1"
    if /i "!DISPLAY_BRANCH!"=="v2" set "BRANCH_NOTE= - JrBot V2 voz"
    if /i "!DISPLAY_BRANCH!"=="test/develop_wifi_ram_light" set "BRANCH_NOTE= - RAM leve validada"
    if /i "!DISPLAY_BRANCH!"=="test/develop_wifi_ram_light_provisioning" set "BRANCH_NOTE= - RAM leve + Wi-Fi pelo celular"
    if /i "!DISPLAY_BRANCH:~0,8!"=="feature/" set "BRANCH_NOTE= - desenvolvimento / teste"
    if /i "!DISPLAY_BRANCH:~0,7!"=="hotfix/" set "BRANCH_NOTE= - correcao"
    if /i "!DISPLAY_BRANCH:~0,4!"=="fix/" set "BRANCH_NOTE= - correcao"
    if defined CURRENT_BRANCH if /i "!DISPLAY_BRANCH!"=="!CURRENT_BRANCH!" set "BRANCH_NOTE=!BRANCH_NOTE! [ATUAL]"
    echo   [%%N] !DISPLAY_BRANCH!!BRANCH_NOTE!
)
echo.

if "!CURRENT_ACTIVE!"=="1" (
    set /p "CHANNEL=Digite o numero da versao (ENTER = !CURRENT_BRANCH!): "
    if "!CHANNEL!"=="" (
        set "TARGET_BRANCH=!CURRENT_BRANCH!"
        goto branch_selected
    )
) else (
    if defined CURRENT_BRANCH echo [INFO] Branch antiga detectada: !CURRENT_BRANCH!
    set /p "CHANNEL=Digite o numero da versao: "
)

echo(!CHANNEL!| findstr /r "^[0-9][0-9]*$" >nul
if errorlevel 1 (
    echo [ERRO] Opcao invalida: !CHANNEL!
    exit /b 1
)
if !CHANNEL! LSS 1 (
    echo [ERRO] Opcao fora da lista.
    exit /b 1
)
if !CHANNEL! GTR !BRANCH_COUNT! (
    echo [ERRO] Opcao fora da lista.
    exit /b 1
)
for %%N in (!CHANNEL!) do set "TARGET_BRANCH=!BRANCH_%%N!"

:branch_selected
if not defined TARGET_BRANCH (
    echo [ERRO] Nenhuma versao selecionada.
    exit /b 1
)
echo [OK] Versao selecionada: !TARGET_BRANCH!
exit /b 0

:select_and_sync
echo.
echo ============================================================
echo [GITHUB] Sincronizando JrBot
echo ============================================================

if exist "%PROJECT_DIR%\.git\" goto existing_repo

set "CURRENT_BRANCH="
call :choose_branch
if errorlevel 1 exit /b 1

echo [INFO] Primeira instalacao. Baixando !TARGET_BRANCH!...
if exist "%CLONE_TEMP%" rmdir /s /q "%CLONE_TEMP%"
git clone --branch "!TARGET_BRANCH!" --single-branch "%REPO_URL%" "%CLONE_TEMP%"
if errorlevel 1 (
    echo [ERRO] Nao foi possivel baixar !TARGET_BRANCH!.
    exit /b 1
)
xcopy "%CLONE_TEMP%\*" "%PROJECT_DIR%" /E /H /K /Y /I >nul
if errorlevel 1 (
    rmdir /s /q "%CLONE_TEMP%" >nul 2>&1
    echo [ERRO] Falha copiando o projeto.
    exit /b 1
)
rmdir /s /q "%CLONE_TEMP%" >nul 2>&1
echo [OK] Projeto baixado. Versao: !TARGET_BRANCH!
exit /b 0

:existing_repo
pushd "%PROJECT_DIR%"
for /f "delims=" %%B in ('git branch --show-current') do set "CURRENT_BRANCH=%%B"
if not defined CURRENT_BRANCH (
    echo [ERRO] Repositorio em detached HEAD.
    popd
    exit /b 1
)

rem O runner temporario permite restaurar o instalador antes da verificacao.
git restore --source=HEAD --worktree -- "INSTALAR.bat" >nul 2>&1
if errorlevel 1 git checkout -- "INSTALAR.bat" >nul 2>&1

git status --porcelain > "!STATUS_TMP!"
findstr /l /v /x /c:"?? firmware/dependencies.lock" "!STATUS_TMP!" > "!STATUS_FILTERED_TMP!"
for %%A in ("!STATUS_FILTERED_TMP!") do set "STATUS_SIZE=%%~zA"
if not "!STATUS_SIZE!"=="0" (
    rem Atualizar sempre a partir do GitHub; preservar edicoes fora da instalacao.
    echo [INFO] Guardando alteracoes locais para atualizar pelo GitHub...
    git stash push --include-untracked -m "JrBot INSTALAR backup automatico"
    if errorlevel 1 (
        echo [ERRO] Nao foi possivel guardar as alteracoes locais. Atualizacao interrompida.
        popd
        exit /b 1
    )
    rem Nao reaplicar o backup: a instalacao deve usar os arquivos do GitHub.
    git status --porcelain > "!STATUS_TMP!"
    findstr /l /v /x /c:"?? firmware/dependencies.lock" "!STATUS_TMP!" > "!STATUS_FILTERED_TMP!"
    for %%A in ("!STATUS_FILTERED_TMP!") do set "STATUS_SIZE=%%~zA"
    if not "!STATUS_SIZE!"=="0" (
        echo [ERRO] Ainda existem arquivos locais impedindo a atualizacao.
        type "!STATUS_FILTERED_TMP!"
        popd
        exit /b 1
    )
)
if exist "!STATUS_TMP!" del "!STATUS_TMP!" >nul 2>&1
if exist "!STATUS_FILTERED_TMP!" del "!STATUS_FILTERED_TMP!" >nul 2>&1

call :choose_branch
if errorlevel 1 (
    popd
    exit /b 1
)

rem O instalador consulta TODAS as branches do GitHub; nao limita o remote a uma branch.
echo [INFO] Atualizando a versao !TARGET_BRANCH!...
rem O fetch explicito baixa refs, mas --track tambem consulta remote.origin.fetch.
rem Clones --single-branch precisam do mapeamento persistente de todas as branches.
git config --replace-all remote.origin.fetch "+refs/heads/*:refs/remotes/origin/*"
if errorlevel 1 (
    echo [ERRO] Nao foi possivel configurar o rastreamento das branches.
    popd
    exit /b 1
)
git fetch --no-tags --prune origin "+refs/heads/*:refs/remotes/origin/*"
if errorlevel 1 (
    echo [ERRO] Nao foi possivel baixar !TARGET_BRANCH!. Consulte a lista novamente.
    popd
    exit /b 1
)

git show-ref --verify --quiet "refs/remotes/origin/!TARGET_BRANCH!"
if errorlevel 1 (
    echo [ERRO] Versao remota nao encontrada: !TARGET_BRANCH!
    popd
    exit /b 1
)

if /i "!TARGET_BRANCH!"=="!CURRENT_BRANCH!" goto update_target

echo [INFO] Trocando !CURRENT_BRANCH! -^> !TARGET_BRANCH!...
git show-ref --verify --quiet "refs/heads/!TARGET_BRANCH!"
if errorlevel 1 (
    git switch --track -c "!TARGET_BRANCH!" "refs/remotes/origin/!TARGET_BRANCH!"
) else (
    git switch "!TARGET_BRANCH!"
)
if errorlevel 1 (
    echo [ERRO] Nao foi possivel trocar de versao.
    popd
    exit /b 1
)

:update_target
rem Configura tambem branches locais que ja existiam sem upstream correto.
git branch --set-upstream-to="origin/!TARGET_BRANCH!" "!TARGET_BRANCH!"
if errorlevel 1 (
    echo [ERRO] Nao foi possivel vincular a branch local ao GitHub.
    popd
    exit /b 1
)
git merge --ff-only "refs/remotes/origin/!TARGET_BRANCH!"
if errorlevel 1 (
    echo [ERRO] A branch local divergiu do GitHub.
    echo Nenhum reset automatico sera realizado.
    popd
    exit /b 1
)
for /f "delims=" %%C in ('git rev-parse --short HEAD') do echo [OK] !TARGET_BRANCH! atualizada. Commit: %%C
popd
exit /b 0

:updater_failure
if exist "!STATUS_TMP!" del "!STATUS_TMP!" >nul 2>&1
if exist "!STATUS_FILTERED_TMP!" del "!STATUS_FILTERED_TMP!" >nul 2>&1
echo.
echo ============================================================
echo [FALHA] Nao foi possivel atualizar o projeto.
echo ============================================================
echo Nenhum reset automatico foi executado.
pause
exit /b 1

rem ============================================================
rem EXECUCAO LOCAL DA VERSAO SELECIONADA
rem ============================================================
:local_entry
set "PYTHONUTF8=1"
set "PYTHONIOENCODING=utf-8"
set "ACTION=%~1"
if "%ACTION%"=="" set "ACTION=all"
if not "%~2"=="" set "JR_FLASH_PORT=%~2"
set "PORT_FILE=%TEMP%\jrbot_port_%RANDOM%_%RANDOM%.txt"
cd /d "%~dp0"

set "CURRENT_BRANCH="
set "JRBOT_WIFI_RAM_LIGHT_BUILD="
set "JRBOT_TTS_CMAKE_ARGS="
for /f "delims=" %%B in ('git branch --show-current 2^>nul') do set "CURRENT_BRANCH=%%B"
rem Main V2.1 uses vTTS; develop V2.2 combines vTTS, WakeNet and BabyTalk.
set "JRBOT_VOICE_UNIFIED="
if /i "%CURRENT_BRANCH%"=="test/voice-unified" set "JRBOT_VOICE_UNIFIED=1"
if /i "%CURRENT_BRANCH%"=="develop" set "JRBOT_VOICE_UNIFIED=1"
set "JRBOT_STT_PANEL="
if /i "%CURRENT_BRANCH%"=="test/babytalk-panel" set "JRBOT_STT_PANEL=1"
set "JRBOT_BABYTALK_TEST="
if /i "%CURRENT_BRANCH%"=="test/babytalk-hw04" set "JRBOT_BABYTALK_TEST=1"
set "JRBOT_VTTS_BRANCH="
if /i "%CURRENT_BRANCH%"=="main" set "JRBOT_VTTS_BRANCH=1"
if /i "%CURRENT_BRANCH%"=="test/wifi-direct" set "JRBOT_VTTS_BRANCH=1"
set "JRBOT_RAM_LIGHT_BRANCH="
if /i "%CURRENT_BRANCH%"=="test/develop_wifi_ram_light" set "JRBOT_RAM_LIGHT_BRANCH=1"
if /i "%CURRENT_BRANCH%"=="test/develop_wifi_ram_light_provisioning" set "JRBOT_RAM_LIGHT_BRANCH=1"

if defined JRBOT_VOICE_UNIFIED (
    set "BUILD_DIR=b-voice-unified"
    set "SDKCONFIG_FILE=sdkconfig.voice-unified"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    set "JRBOT_TTS_CMAKE_ARGS=-D JRBOT_ENABLE_VTTS=ON -D JRBOT_ENABLE_BABYTALK=ON -D JRBOT_VOICE_UNIFIED=ON"
) else if defined JRBOT_VTTS_BRANCH (
    rem Main and develop: ESP-IDF 6.1.1 + offline vTTS + HTTPS + WakeNet10.
    set "BUILD_DIR=b-develop-vtts"
    if /i "%CURRENT_BRANCH%"=="main" set "BUILD_DIR=b-main-vtts"
    if /i "%CURRENT_BRANCH%"=="test/wifi-direct" set "BUILD_DIR=b-wifi-direct-vtts"
    set "SDKCONFIG_FILE=sdkconfig.develop_vtts"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    set "JRBOT_TTS_CMAKE_ARGS=-D JRBOT_ENABLE_VTTS=ON"
) else if defined JRBOT_STT_PANEL (
    set "BUILD_DIR=b-babytalk-panel"
    set "SDKCONFIG_FILE=sdkconfig.babytalk-panel"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    set "JRBOT_TTS_CMAKE_ARGS=-D JRBOT_ENABLE_VTTS=OFF -D JRBOT_ENABLE_BABYTALK=ON"
) else if /i "%CURRENT_BRANCH%"=="feature/esp-sr-ola-esp-autonomo" (
    rem WakeNet10 portugues + sistema principal; build isolado do firmware aprovado.
    set "BUILD_DIR=b-ola-esp"
    set "SDKCONFIG_FILE=sdkconfig.ola-esp-autonomo"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    if not exist "firmware\sdkconfig.ola-esp-autonomo" if exist "firmware\sdkconfig.develop_wifi_ram_light" (
        copy /y "firmware\sdkconfig.develop_wifi_ram_light" "firmware\sdkconfig.ola-esp-autonomo" >nul
        if errorlevel 1 goto failure
    )
) else if /i "%CURRENT_BRANCH%"=="feature/v1.6.3-live" (
    rem V1.6.3 final: Live WebRTC full-duplex + JPEG DataChannel.
    set "BUILD_DIR=build-feature-v1.6.3-live-final"
    set "SDKCONFIG_FILE=sdkconfig.feature-v1.6.3-live-final"
) else if /i "%CURRENT_BRANCH%"=="feature/live-audio-lab" (
    rem Isolated Audio Lab experiment: same RAM-light profile as approved V1.8.1S.
    set "BUILD_DIR=b-audio-lab"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
) else if /i "%CURRENT_BRANCH%"=="feature/wifi-dashboard" (
    rem V1.8.3S Wi-Fi dashboard test; reuse the stable V1.8.2S RAM-light build profile.
    set "BUILD_DIR=b-wifi-tab"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
) else if /i "%CURRENT_BRANCH%"=="test/develop_wifi_ram_light_04" (
    rem Teste isolado da ordem dos fragmentos JPEG no DataChannel.
    set "BUILD_DIR=build-develop-wifi-ram-light-04"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light_04"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    if not exist "firmware\sdkconfig.develop_wifi_ram_light_04" (
        if exist "firmware\sdkconfig.develop_wifi_ram_light_03" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light_03" "firmware\sdkconfig.develop_wifi_ram_light_04" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi_ram_light_02" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light_02" "firmware\sdkconfig.develop_wifi_ram_light_04" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi_ram_light" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light" "firmware\sdkconfig.develop_wifi_ram_light_04" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi" (
            copy /y "firmware\sdkconfig.develop_wifi" "firmware\sdkconfig.develop_wifi_ram_light_04" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop-v1.6.3" (
            copy /y "firmware\sdkconfig.develop-v1.6.3" "firmware\sdkconfig.develop_wifi_ram_light_04" >nul
            if errorlevel 1 goto failure
        )
    )
) else if /i "%CURRENT_BRANCH%"=="test/develop_wifi_ram_light_03" (
    rem Identificacao do firmware exibida pelo status no portal e nos logs.
    set "BUILD_DIR=build-develop-wifi-ram-light-03"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light_03"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    if not exist "firmware\sdkconfig.develop_wifi_ram_light_03" (
        if exist "firmware\sdkconfig.develop_wifi_ram_light_02" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light_02" "firmware\sdkconfig.develop_wifi_ram_light_03" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi_ram_light" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light" "firmware\sdkconfig.develop_wifi_ram_light_03" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi" (
            copy /y "firmware\sdkconfig.develop_wifi" "firmware\sdkconfig.develop_wifi_ram_light_03" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop-v1.6.3" (
            copy /y "firmware\sdkconfig.develop-v1.6.3" "firmware\sdkconfig.develop_wifi_ram_light_03" >nul
            if errorlevel 1 goto failure
        )
    )
) else if /i "%CURRENT_BRANCH%"=="test/develop_wifi_ram_light_02" (
    rem Segunda rodada isolada: fila de audio WebRTC na PSRAM.
    set "BUILD_DIR=build-develop-wifi-ram-light-02"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light_02"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    if not exist "firmware\sdkconfig.develop_wifi_ram_light_02" (
        if exist "firmware\sdkconfig.develop_wifi_ram_light" (
            copy /y "firmware\sdkconfig.develop_wifi_ram_light" "firmware\sdkconfig.develop_wifi_ram_light_02" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop_wifi" (
            copy /y "firmware\sdkconfig.develop_wifi" "firmware\sdkconfig.develop_wifi_ram_light_02" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop-v1.6.3" (
            copy /y "firmware\sdkconfig.develop-v1.6.3" "firmware\sdkconfig.develop_wifi_ram_light_02" >nul
            if errorlevel 1 goto failure
        )
    )
) else if defined JRBOT_RAM_LIGHT_BRANCH (
    rem Branch fixa de testes: isola o build pela versao real do firmware.
    set "JRBOT_RAM_LIGHT_VERSION="
    if not exist "firmware\version.txt" (
        echo [ERRO] firmware\version.txt nao encontrado.
        goto failure
    )
    set /p "JRBOT_RAM_LIGHT_VERSION=" < "firmware\version.txt"
    if not defined JRBOT_RAM_LIGHT_VERSION (
        echo [ERRO] Versao do firmware vazia.
        goto failure
    )
    rem Caminho curto evita exceder MAX_PATH nos objetos do ESP-IDF no Windows.
    set "BUILD_DIR=b-!JRBOT_RAM_LIGHT_VERSION:~-8!"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi_ram_light"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    set "JRBOT_WIFI_RAM_LIGHT_BUILD=1"
    if not exist "firmware\sdkconfig.develop_wifi_ram_light" (
        if exist "firmware\sdkconfig.develop_wifi" (
            copy /y "firmware\sdkconfig.develop_wifi" "firmware\sdkconfig.develop_wifi_ram_light" >nul
            if errorlevel 1 goto failure
        ) else if exist "firmware\sdkconfig.develop-v1.6.3" (
            copy /y "firmware\sdkconfig.develop-v1.6.3" "firmware\sdkconfig.develop_wifi_ram_light" >nul
            if errorlevel 1 goto failure
        )
    )
) else if /i "%CURRENT_BRANCH%"=="develop_wifi" (
    rem Baseline da main: build isolado e copia dos ajustes locais ja usados na main.
    set "BUILD_DIR=build-develop-wifi-baseline"
    set "SDKCONFIG_FILE=sdkconfig.develop_wifi"
    set "JRBOT_WIFI_MEMORY_BUILD=1"
    if not exist "firmware\sdkconfig.develop_wifi" (
        if exist "firmware\sdkconfig.develop-v1.6.3" (
            copy /y "firmware\sdkconfig.develop-v1.6.3" "firmware\sdkconfig.develop_wifi" >nul
            if errorlevel 1 goto failure
            echo [INFO] Ajustes locais da main copiados para develop_wifi.
        )
    )
) else if /i "%CURRENT_BRANCH%"=="v1.7-v2" (
    rem Branch historica da derivacao experimental que originou a V1.7.04.
    set "BUILD_DIR=build-v1.7-v2"
    set "SDKCONFIG_FILE=sdkconfig.develop-v1.6.3"
) else if /i "%CURRENT_BRANCH%"=="V1s-00" (
    rem V1S App 03: expressoes completas e execucao generica de Skills licenciadas.
    set "BUILD_DIR=build-v1s-app-03"
    set "SDKCONFIG_FILE=sdkconfig.develop-v1.6.3"
) else if /i "%CURRENT_BRANCH%"=="test/jrbot-v1s-00" (
    rem V1S: variante experimental Solana/JrSkill baseada na V1.7 validada.
    set "BUILD_DIR=build-v1s-00"
    set "SDKCONFIG_FILE=sdkconfig.develop-v1.6.3"
) else if /i "%CURRENT_BRANCH%"=="v2" (
    set "BUILD_DIR=build-runtime-api-v1-05"
    set "SDKCONFIG_FILE=sdkconfig.runtime-api-v1-05"
) else (
    set "BUILD_DIR=build-runtime-api-v1-02"
    set "SDKCONFIG_FILE=sdkconfig.runtime-api-v1-02"
)

set "JRBOT_IDF61_BRANCH=%JRBOT_VTTS_BRANCH%"
if defined JRBOT_BABYTALK_TEST set "JRBOT_IDF61_BRANCH=1"
if defined JRBOT_STT_PANEL set "JRBOT_IDF61_BRANCH=1"
if defined JRBOT_VOICE_UNIFIED set "JRBOT_IDF61_BRANCH=1"

if /i "%ACTION%"=="help" goto help
if /i "%ACTION%"=="panel" goto panel

call :ensure_idf
if errorlevel 1 goto failure

if /i "%ACTION%"=="build" goto prepare
if /i "%ACTION%"=="flash" goto select_then_prepare
if /i "%ACTION%"=="all" goto select_then_prepare
if /i "%ACTION%"=="menuconfig" goto menuconfig
if /i "%ACTION%"=="https" goto https_diagnostics

echo ERRO: opcao invalida: %ACTION%
goto help

:ensure_idf
set "IDF_EXPORT="
if defined JRBOT_IDF61_BRANCH (
    rem vTTS target: official EIM installation at C:\esp6\release-v6.1\esp-idf.
    if exist "C:\esp6\release-v6.1\esp-idf\export.bat" set "IDF_EXPORT=C:\esp6\release-v6.1\esp-idf\export.bat"
    if not defined IDF_EXPORT for /d %%D in ("C:\Espressif\frameworks\esp-idf-v6.1*") do if exist "%%~fD\export.bat" set "IDF_EXPORT=%%~fD\export.bat"
    if not defined IDF_EXPORT for /d %%D in ("%USERPROFILE%\esp\v6.1*") do if exist "%%~fD\export.bat" set "IDF_EXPORT=%%~fD\export.bat"
    if not defined IDF_EXPORT if defined IDF_PATH if exist "%IDF_PATH%\export.bat" set "IDF_EXPORT=%IDF_PATH%\export.bat"
) else (
    if defined IDF_PATH if exist "%IDF_PATH%\export.bat" set "IDF_EXPORT=%IDF_PATH%\export.bat"
    if not defined IDF_EXPORT for /d %%D in ("%USERPROFILE%\esp\v5.5*") do if exist "%%~fD\export.bat" set "IDF_EXPORT=%%~fD\export.bat"
    if not defined IDF_EXPORT for /d %%D in ("C:\Espressif\frameworks\esp-idf-v5.5*") do if exist "%%~fD\export.bat" set "IDF_EXPORT=%%~fD\export.bat"
)
if not defined IDF_EXPORT (
    if defined JRBOT_IDF61_BRANCH (
        echo [ERRO] ESP-IDF 6.1.x nao foi localizado.
        echo Instale ESP-IDF 6.1.1 pelo EIM uma vez e execute INSTALAR.bat novamente.
    ) else (
        echo [ERRO] ESP-IDF 5.5.x nao foi localizado.
        echo Instale ESP-IDF 5.5.x uma vez e execute INSTALAR.bat novamente.
    )
    exit /b 1
)
rem The Windows shortcut may inherit the EIM default idf6.1_py3.13_env,
rem while this PC's working IDF 6.1 Python is in tools\python\release-v6.1\venv.
rem Resolve an EXISTING Python environment before export.bat, without installing
rem anything or changing the globally configured Windows environment.
if defined JRBOT_IDF61_BRANCH (
    if exist "C:\Espressif\tools\python\release-v6.1\venv\Scripts\python.exe" (
        set "IDF_TOOLS_PATH=C:\Espressif"
        set "IDF_PYTHON_ENV_PATH=C:\Espressif\tools\python\release-v6.1\venv"
    ) else (
        rem Reject a stale inherited path; keep valid EIM installations.
        if defined IDF_PYTHON_ENV_PATH if not exist "!IDF_PYTHON_ENV_PATH!\Scripts\python.exe" set "IDF_PYTHON_ENV_PATH="
        if not defined IDF_PYTHON_ENV_PATH (
            for /d %%D in ("C:\Espressif\python_env\idf6.1_py*_env") do if exist "%%~fD\Scripts\python.exe" (
                set "IDF_TOOLS_PATH=C:\Espressif"
                set "IDF_PYTHON_ENV_PATH=%%~fD"
            )
        )
        if not defined IDF_PYTHON_ENV_PATH (
            for /d %%D in ("%USERPROFILE%\.espressif\python_env\idf6.1_py*_env") do if exist "%%~fD\Scripts\python.exe" (
                set "IDF_TOOLS_PATH=%USERPROFILE%\.espressif"
                set "IDF_PYTHON_ENV_PATH=%%~fD"
            )
        )
    )
    if not defined IDF_PYTHON_ENV_PATH (
        echo [ERRO] Python do ESP-IDF 6.1 nao encontrado.
        echo [DICA] Execute a instalacao do ESP-IDF 6.1.1 pelo EIM uma unica vez.
        exit /b 1
    )
    if not exist "!IDF_PYTHON_ENV_PATH!\Scripts\python.exe" (
        echo [ERRO] Ambiente Python invalido: !IDF_PYTHON_ENV_PATH!
        exit /b 1
    )
    echo [INFO] Python ESP-IDF 6.1 encontrado: !IDF_PYTHON_ENV_PATH!
    rem Ensure python.exe used by export.bat belongs to the selected environment.
    set "PATH=!IDF_PYTHON_ENV_PATH!\Scripts;!PATH!"
)
rem Validate the selected SDK/venv before export, restoring only missing metadata.
if defined JRBOT_IDF61_BRANCH (
    "%IDF_PYTHON_ENV_PATH%\Scripts\python.exe" "%~dp0tools\prepare_idf_environment.py" --export "%IDF_EXPORT%" --python-env "%IDF_PYTHON_ENV_PATH%" --expected 6.1
    if errorlevel 1 exit /b 1
)

echo [INFO] Carregando ambiente ESP-IDF...
call "%IDF_EXPORT%"
if errorlevel 1 (
    echo [ERRO] export.bat do ESP-IDF falhou.
    exit /b 1
)
if not defined IDF_PATH if exist "%~dp0" (
    echo [ERRO] IDF_PATH nao foi definido pelo export.bat.
    exit /b 1
)
if not exist "%IDF_PATH%\tools\idf.py" (
    echo [ERRO] idf.py nao encontrado em %IDF_PATH%\tools.
    exit /b 1
)
if not defined IDF_PYTHON_ENV_PATH (
    echo [ERRO] IDF_PYTHON_ENV_PATH nao foi definido pelo export.bat.
    exit /b 1
)
if defined JRBOT_IDF61_BRANCH (
    rem export.bat may print Activation script failed but return code 0.
    rem Explicitly verify the same tool-export operation before reporting [OK].
    "%IDF_PYTHON_ENV_PATH%\Scripts\python.exe" "%IDF_PATH%\tools\idf_tools.py" export --format key-value >nul
    if errorlevel 1 (
        echo [ERRO] ESP-IDF 6.1.x incompleto: uma ou mais ferramentas nao estao instaladas.
        echo [DICA] Instale as ferramentas exibidas acima usando idf_tools.py install.
        echo [DICA] Nao grave o firmware antes de corrigir o ambiente.
        exit /b 1
    )
    rem Use official source metadata, avoiding git describe on tagless SDK installs.
    "%IDF_PYTHON_ENV_PATH%\Scripts\python.exe" "%~dp0tools\prepare_idf_environment.py" --idf-root "%IDF_PATH%" --expected 6.1 --version-only
    if errorlevel 1 (
        echo [ERRO] Esta versao do JrBot requer ESP-IDF 6.1.x para vTTS.
        echo Abra o terminal IDF_PowerShell 6.1.1 ou instale a versao pelo EIM.
        exit /b 1
    )
)
where cmake.exe >nul 2>&1
if errorlevel 1 (
    echo [ERRO] CMake nao foi adicionado ao PATH pelo export.bat.
    exit /b 1
)
echo [OK] ESP-IDF: %IDF_PATH%
echo [OK] Python env: %IDF_PYTHON_ENV_PATH%
exit /b 0

:select_then_prepare
call :select_port
if errorlevel 1 goto failure
goto prepare

:select_port
if defined JR_FLASH_PORT (
    echo Porta de gravacao definida: %JR_FLASH_PORT%
    exit /b 0
)
python tools\select_port.py --output "%PORT_FILE%"
if errorlevel 1 (
    if exist "%PORT_FILE%" del /q "%PORT_FILE%" >nul 2>&1
    exit /b 1
)
set /p JR_FLASH_PORT=<"%PORT_FILE%"
del /q "%PORT_FILE%" >nul 2>&1
if not defined JR_FLASH_PORT (
    echo ERRO: nenhuma porta foi selecionada.
    exit /b 1
)
echo Porta escolhida: %JR_FLASH_PORT%
exit /b 0

:check
python tools\generate_pinmap.py --check
if errorlevel 1 exit /b 1
python tests\hardware\test_pin_policy.py
if errorlevel 1 exit /b 1
exit /b 0

:prepare
if defined JRBOT_VOICE_UNIFIED (
    echo [INTEGRACAO] WakeNet + vTTS S/M + BabyTalk na mesma aplicacao.
    python tools\stamp_firmware_revision.py
    if errorlevel 1 goto failure
    python tools\prepare_https_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_vtts_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_voice_unified.py
    if errorlevel 1 goto failure
)
if defined JRBOT_STT_PANEL (
    echo [TESTE] Ola ESP - bip - 5 segundos em ingles - JR_STT_TEXT no log Serial do painel.
    echo [INFO] Sintese de voz desativada apenas nesta branch experimental.
    python tools\stamp_firmware_revision.py
    if errorlevel 1 goto failure
    python tools\prepare_https_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_babytalk_panel.py
    if errorlevel 1 goto failure
)
if defined JRBOT_BABYTALK_TEST goto prepare_babytalk
if defined JRBOT_VTTS_BRANCH (
    echo [INFO] Registrando a versao e o commit Git na imagem do firmware...
    python tools\stamp_firmware_revision.py
    if errorlevel 1 goto failure
    echo [INFO] Verificando certificado HTTPS local do JrBot...
    python tools\prepare_https_develop.py
    if errorlevel 1 goto failure
    echo [INFO] Preparando runtime/modelos vTTS pt-BR a partir do teste aprovado...
    python tools\prepare_vtts_develop.py
    if errorlevel 1 goto failure
    rem Fix existing local sdkconfig: sdkconfig.defaults alone does not override it.
    rem mDNS 1.14.0 assumes two interface entries when checking duplicate netifs.
    python tools\ensure_sdkconfig.py "firmware\%SDKCONFIG_FILE%" "CONFIG_MDNS_MAX_INTERFACES" "2"
    if errorlevel 1 goto failure
)
call :check
if errorlevel 1 goto failure
pushd firmware
if exist "%SDKCONFIG_FILE%" (
    echo [INFO] Garantindo suporte WebSocket no sdkconfig existente...
    python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "CONFIG_HTTPD_WS_SUPPORT" "y"
    if errorlevel 1 (
        popd
        goto failure
    )
)
if /i "%CURRENT_BRANCH%"=="develop_wifi" (
    python "..\tools\ensure_mdns_sdkconfig.py" "%SDKCONFIG_FILE%"
    if errorlevel 1 (
        popd
        goto failure
    )
    python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "CONFIG_FREERTOS_USE_TRACE_FACILITY" "y"
    if errorlevel 1 (
        popd
        goto failure
    )
    python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "CONFIG_HEAP_TASK_TRACKING" "y"
    if errorlevel 1 (
        popd
        goto failure
    )
    python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "CONFIG_HEAP_TRACK_DELETED_TASKS" "y"
    if errorlevel 1 (
        popd
        goto failure
    )
)
if defined JRBOT_WIFI_RAM_LIGHT_BUILD (
    python "..\tools\ensure_mdns_sdkconfig.py" "%SDKCONFIG_FILE%"
    if errorlevel 1 (
        popd
        goto failure
    )
    for %%K in (CONFIG_HEAP_TASK_TRACKING CONFIG_HEAP_TRACK_DELETED_TASKS CONFIG_HM1055_SUPPORT CONFIG_HM0360_SUPPORT CONFIG_NT99141_SUPPORT CONFIG_OV3660_SUPPORT CONFIG_OV2640_SUPPORT CONFIG_OV7670_SUPPORT) do (
        python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "%%K" "n"
        if errorlevel 1 (
            popd
            goto failure
        )
    )
    for %%K in (CONFIG_ESP_WIFI_STATIC_RX_BUFFER_NUM CONFIG_ESP_WIFI_STATIC_TX_BUFFER_NUM) do (
        python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "%%K" "8"
        if errorlevel 1 (
            popd
            goto failure
        )
    )
)
if /i "%CURRENT_BRANCH%"=="feature/esp-sr-ola-esp-autonomo" (
    echo [INFO] Selecionando somente WakeNet10 pt-BR Ola ESP...
    for %%K in (CONFIG_SR_WN_WN9_HIESP CONFIG_SR_MN_EN_MULTINET6_QUANT) do (
        python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "%%K" "n"
        if errorlevel 1 (
            popd
            goto failure
        )
    )
    for %%K in (CONFIG_SR_WN_WN10_PT_OLAESP CONFIG_SR_MN_EN_NONE CONFIG_MODEL_IN_FLASH) do (
        python "..\tools\ensure_sdkconfig.py" "%SDKCONFIG_FILE%" "%%K" "y"
        if errorlevel 1 (
            popd
            goto failure
        )
    )
)
python "%IDF_PATH%\tools\idf.py" -B %BUILD_DIR% -D SDKCONFIG=%SDKCONFIG_FILE% %JRBOT_TTS_CMAKE_ARGS% build
if errorlevel 1 (
    popd
    goto failure
)
if defined JRBOT_WIFI_MEMORY_BUILD (
    echo [INFO] Incorporando inventario completo da RAM do ELF/map...
    python "..\tools\build_memory_report.py" --build-dir "%BUILD_DIR%" --sdkconfig "%SDKCONFIG_FILE%" --rebuild
    if errorlevel 1 (
        popd
        goto failure
    )
)
rem Revalidar tambem builds incrementais antes de anunciar sucesso ou gravar.
if defined JRBOT_VOICE_UNIFIED (
    python "..\tools\check_tts_acceleration.py" --elf "%BUILD_DIR%\jrbot_v2.elf"
    if errorlevel 1 (
        popd
        goto failure
    )
    python "..\tools\check_voice_unified.py" --build-dir "%BUILD_DIR%"
    if errorlevel 1 (
        popd
        goto failure
    )
)
if defined JRBOT_VTTS_BRANCH (
    python "..\tools\check_tts_acceleration.py" --elf "%BUILD_DIR%\jrbot_v2.elf"
    if errorlevel 1 (
        popd
        goto failure
    )
)
if /i "%ACTION%"=="build" (
    popd
    goto success
)
echo.
if defined JRBOT_VTTS_BRANCH (
    echo [AUTO] Build concluido; iniciando a gravacao automatica na porta %JR_FLASH_PORT%.
    echo [INFO] Firmware vTTS/HTTPS da branch %CURRENT_BRANCH% sera instalado na placa.
)
for /f "delims=" %%G in ('git rev-parse --short=8 HEAD') do echo [INFO] Gravando codigo GitHub commit %%G em %JR_FLASH_PORT%.
echo Gravando JrBot em %JR_FLASH_PORT%...
python "%IDF_PATH%\tools\idf.py" -B %BUILD_DIR% -D SDKCONFIG=%SDKCONFIG_FILE% %JRBOT_TTS_CMAKE_ARGS% -p "%JR_FLASH_PORT%" flash
if errorlevel 1 (
    popd
    goto failure
)
popd
echo [GRAVADO] ESP-IDF confirmou o envio do firmware para %JR_FLASH_PORT%.
if exist firmware\version.txt (
    set /p "FW_VERSION=" < "firmware\version.txt"
    echo [OK] Versao enviada para ESP32: !FW_VERSION!
)
echo [INFO] Confirme a versao instalada no campo Firmware do painel ou em /status.
if /i "%ACTION%"=="flash" goto success
goto panel


:prepare_babytalk
echo [TESTE] BabyTalk: transcricao em ingles no ESP32-S3, sem rede.
echo [INFO] Aplicacao isolada; para voltar ao robo completo, reinstale main.
python tools\prepare_babytalk_hw04.py
if errorlevel 1 goto failure
pushd "%~dp0.babytalk-hw04\project"
if errorlevel 1 goto failure
if /i "%ACTION%"=="menuconfig" (
    python "%IDF_PATH%\tools\idf.py" -B build menuconfig
    set "RC=!errorlevel!"
    popd
    if not "!RC!"=="0" goto failure
    goto success
)
python "%IDF_PATH%\tools\idf.py" -B build build
if errorlevel 1 (
    popd
    goto failure
)
if /i "%ACTION%"=="build" (
    popd
    goto success
)
rem Model is included in the official flash target through its named partition.
python "%IDF_PATH%\tools\idf.py" -B build -p "%JR_FLASH_PORT%" flash
if errorlevel 1 (
    popd
    goto failure
)
echo [OK] JrBot_V2.2_BABYTALK_TEST e modelo instalados.
echo [TESTE] Aguarde JR_STT_READY. ENTER inicia; aguarde FALE AGORA. Outro ENTER ou uma pausa encerra.
if /i not "%ACTION%"=="flash" (
    python "%IDF_PATH%\tools\idf.py" -B build -p "%JR_FLASH_PORT%" monitor
    set "RC=!errorlevel!"
    popd
    if not "!RC!"=="0" goto failure
) else (
    popd
)
goto success

:menuconfig
if defined JRBOT_VOICE_UNIFIED (
    echo [INTEGRACAO] WakeNet + vTTS S/M + BabyTalk na mesma aplicacao.
    python tools\stamp_firmware_revision.py
    if errorlevel 1 goto failure
    python tools\prepare_https_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_vtts_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_voice_unified.py
    if errorlevel 1 goto failure
)
if defined JRBOT_STT_PANEL (
    echo [TESTE] Ola ESP - bip - 5 segundos em ingles - JR_STT_TEXT no log Serial do painel.
    echo [INFO] Sintese de voz desativada apenas nesta branch experimental.
    python tools\stamp_firmware_revision.py
    if errorlevel 1 goto failure
    python tools\prepare_https_develop.py
    if errorlevel 1 goto failure
    python tools\prepare_babytalk_panel.py
    if errorlevel 1 goto failure
)
if defined JRBOT_BABYTALK_TEST goto prepare_babytalk
call :check
if errorlevel 1 goto failure
pushd firmware
python "%IDF_PATH%\tools\idf.py" -B %BUILD_DIR% -D SDKCONFIG=%SDKCONFIG_FILE% %JRBOT_TTS_CMAKE_ARGS% menuconfig
set "RC=%errorlevel%"
popd
if not "%RC%"=="0" goto failure
goto success

:https_diagnostics
rem Read-only network/certificate report; no prepare, build, flash or monitor.
if defined JR_FLASH_PORT (
    python tools\https_diagnostics.py --ip "%JR_FLASH_PORT%"
) else (
    python tools\https_diagnostics.py
)
if errorlevel 1 goto failure
exit /b 0

:panel
call "%~dp0PAINEL.bat"
exit /b %errorlevel%

:success
echo.
echo ============================================================
echo [SUCESSO] JRBOT PREPARADO
echo ============================================================
if defined CURRENT_BRANCH echo Branch: %CURRENT_BRANCH%
if defined JRBOT_BABYTALK_TEST (
    echo Versao do teste: JrBot_V2.2_BABYTALK_TEST
) else if exist firmware\version.txt (
    set /p "FW_VERSION=" < "firmware\version.txt"
    echo Versao do codigo: !FW_VERSION!
)
if defined JR_FLASH_PORT echo Porta: %JR_FLASH_PORT%
exit /b 0

:failure
if exist "%PORT_FILE%" del /q "%PORT_FILE%" >nul 2>&1
echo.
echo ============================================================
echo [FALHA] Processo interrompido.
echo ============================================================
echo Nenhum reset automatico do repositorio foi executado.
pause
exit /b 1

:help
echo.
echo JrBot - instalador/atualizador
echo.
echo   INSTALAR.bat              escolhe versao, atualiza, compila, grava e abre painel
echo   INSTALAR.bat build        escolhe versao, atualiza e compila
echo   INSTALAR.bat flash        escolhe versao, atualiza, compila e grava
echo   INSTALAR.bat panel        escolhe versao, atualiza e abre painel
echo   INSTALAR.bat https [IP]   atualiza e diagnostica HTTPS, sem gravar
echo   INSTALAR.bat menuconfig   escolhe versao, atualiza e abre menuconfig
echo.
echo O menu consulta todas as branches remotas ativas no GitHub.
echo Branches archive/* nao aparecem no menu.
echo.
exit /b 0
