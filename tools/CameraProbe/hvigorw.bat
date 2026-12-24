@if "%DEBUG%" == "" @echo off
setlocal
set "DEVECO_SDK_HOME=C:\Program Files\Huawei\DevEco Studio\sdk"
set "JAVA_HOME=C:\Program Files\Huawei\DevEco Studio\jbr"
set "PATH=%JAVA_HOME%\bin;%PATH%"
set "NODE_EXE=C:\Program Files\Huawei\DevEco Studio\tools\node\node.exe"
set "HVIGOR_JS=C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.js"
"%NODE_EXE%" "%HVIGOR_JS%" %*
endlocal & exit /b %ERRORLEVEL%