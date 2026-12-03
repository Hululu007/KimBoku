@echo off
setlocal EnableExtensions
chcp 65001 >nul

pushd "%~dp0" >nul
title KimBoKu 一键打包（安装版 + 便携版）

set "NO_PAUSE=0"
set "EXTRA_ARGS="

:parse_args
if "%~1"=="" goto after_args
if /i "%~1"=="--no-pause" (
    set "NO_PAUSE=1"
    shift
    goto parse_args
)
if /i "%~1"=="-NoPause" (
    set "NO_PAUSE=1"
    shift
    goto parse_args
)
set "EXTRA_ARGS=%EXTRA_ARGS% %1"
shift
goto parse_args

:after_args
set "PS_EXE="
where pwsh >nul 2>&1
if not errorlevel 1 (
    set "PS_EXE=pwsh"
) else (
    set "PS_EXE=powershell.exe"
)

echo ======================================================
echo   KimBoKu 一键打包（安装版 + 便携版）
echo   使用解释器: %PS_EXE%
echo   输出目录  : %CD%\dist
echo ======================================================
echo.

"%PS_EXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\build_windows.ps1" -AllowMachineInstallCoexistence %EXTRA_ARGS%
set "EXIT_CODE=%errorlevel%"

echo.
if not "%EXIT_CODE%"=="0" (
    echo [失败] 打包未完成，退出码: %EXIT_CODE%
    echo 请检查上方错误信息（若 KimBoKu.exe 正在运行，请先关闭后再试）。
) else (
    echo [完成] 安装版与便携版已输出至: %CD%\dist
)

popd >nul
if "%NO_PAUSE%"=="0" pause
exit /b %EXIT_CODE%
