@echo off
setlocal enabledelayedexpansion
title Redmi 10C (fog) - OnePlus 8T ColorOS/OxygenOS 13 Fastboot Flasher

echo ================================================================
echo   Redmi 10C (fog) - OnePlus 8T ColorOS/OxygenOS 13 Fastboot
echo ================================================================
echo.

where fastboot >nul 2>&1
if errorlevel 1 (
    echo [ERROR] fastboot.exe tidak ditemukan di PATH!
    echo Instal Android Platform Tools terlebih dahulu, lalu jalankan ulang.
    pause
    exit /b 1
)

if not exist "%~dp0images\super.img" (
    echo [ERROR] File images\super.img tidak ditemukan!
    pause
    exit /b 1
)

echo Pastikan Redmi 10C sudah masuk Fastboot Mode (Vol Down + Power) dan terhubung ke PC.
pause

fastboot getvar product
echo.
echo ^>^>^> Mengatur Active Slot ke A...
fastboot set_active a

for %%v in (vbmeta vbmeta_system vbmeta_vendor) do (
    if exist "%~dp0images\%%v.img" (
        echo ^>^>^> Flashing %%v (disable-verity & disable-verification^)...
        fastboot --disable-verity --disable-verification flash %%v_a "%~dp0images\%%v.img"
        fastboot --disable-verity --disable-verification flash %%v_b "%~dp0images\%%v.img"
    )
)

for %%p in (dtbo vendor_boot boot) do (
    if exist "%~dp0images\%%p.img" (
        echo ^>^>^> Flashing %%p_a dan %%p_b...
        fastboot flash %%p_a "%~dp0images\%%p.img"
        fastboot flash %%p_b "%~dp0images\%%p.img"
    )
)

echo ^>^>^> Flashing super.img (tunggu 1-3 menit)...
fastboot flash super "%~dp0images\super.img"
if errorlevel 1 (
    echo [ERROR] Gagal flash super.img!
    pause
    exit /b 1
)

echo.
set /p DO_WIPE="Format Data sekarang? (WAJIB untuk instalasi pertama!) [y/N]: "
if /I "%DO_WIPE%"=="y" (
    echo ^>^>^> Formatting userdata...
    fastboot -w
)

echo ^>^>^> Rebooting...
fastboot reboot
echo Selesai! Boot pertama memakan waktu 3-6 menit.
pause
