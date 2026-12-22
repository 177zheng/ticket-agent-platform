@echo off
chcp 65001 >nul
title 企业工单多智能体处理平台 - Windows 服务器部署
:: ============================================================
::  适用于 Windows Server
::  使用方式：以管理员身份运行此脚本
:: ============================================================
setlocal enabledelayedexpansion

echo ============================================
echo   企业工单多智能体处理平台 Windows 部署
echo ============================================
echo.

:: ──── 检测管理员权限 ────
net session >nul 2>&1
if errorlevel 1 (
    echo [错误] 请以管理员身份运行此脚本
    echo   右键 deploy-windows.bat → 以管理员身份运行
    pause
    exit /b 1
)

cd /d "%~dp0.."

:: ──── 安装 JDK 21 ────
set "JAVA_HOME=C:\Program Files\Eclipse Adoptium\jdk-21"
set "JAVA_BIN=%JAVA_HOME%\bin\java.exe"

if not exist "%JAVA_BIN%" (
    echo [步骤 1/4] 正在下载安装 JDK 21 ...
    
    set "JDK_URL=https://github.com/adoptium/temurin21-binaries/releases/latest/download/OpenJDK21U-jdk_x64_windows_hotspot_latest.msi"
    set "JDK_MSI=%TEMP%\jdk21.msi"
    
    powershell -Command "Invoke-WebRequest -Uri '%JDK_URL%' -OutFile '%JDK_MSI%'" 
    msiexec /i "%JDK_MSI%" /quiet /norestart
    del "%JDK_MSI%"
    
    echo JDK 21 安装完成
) else (
    echo [步骤 1/4] JDK 21 已安装: %JAVA_HOME%
)

:: ──── 检查 Node.js（前端构建需要）───
where node >nul 2>&1
if errorlevel 1 (
    echo [步骤 2/4] 正在安装 Node.js ...
    powershell -Command "winget install OpenJS.NodeJS.LTS --accept-source-agreements --accept-package-agreements" >nul 2>&1
    echo 请重新打开命令行窗口以使 Node.js 生效，然后重新运行本脚本
    pause
    exit /b 0
)
echo [步骤 2/4] Node.js 已安装: 
node --version

:: ──── 构建前端 ────
echo [步骤 3/4] 构建前端 (Vue + Vite) ...
cd frontend
if not exist "node_modules" (
    call npm install --registry=https://registry.npmmirror.com
)
call npm run build
cd ..
echo 前端构建完成

:: ──── 构建后端 JAR ────
echo [步骤 4/4] 构建后端 (Spring Boot + Maven) ...

:: 使用项目自带的 Maven
if exist "..\tools\maven\bin\mvn.cmd" (
    set "MVN=..\tools\maven\bin\mvn.cmd"
) else (
    :: 尝试系统 Maven
    where mvn >nul 2>&1
    if errorlevel 1 (
        echo [错误] 需要 Maven。请安装 Maven 或确保 ..\tools\maven 存在
        pause
        exit /b 1
    )
    set "MVN=mvn"
)

call "%MVN%" clean package -DskipTests
if errorlevel 1 (
    echo [构建失败] 请检查报错信息
    pause
    exit /b 1
)

echo.
echo ============================================
echo   部署完成！
echo ============================================
echo.
echo   产物: target\ticket-agent-platform-0.1.0-SNAPSHOT.jar
echo.
echo   ==== 运行应用 ====
echo   直接运行:
echo     "..\tools\jdk21\bin\java.exe" -jar target\ticket-agent-platform-0.1.0-SNAPSHOT.jar
echo.
echo   注册为 Windows 服务（开机自启）:
echo     nssm install TicketAgentPlatform "..\tools\jdk21\bin\java.exe" "-jar target\ticket-agent-platform-0.1.0-SNAPSHOT.jar"
echo.
echo   访问地址: http://localhost:8080
echo   管理员账号: admin / admin123
echo ============================================
pause